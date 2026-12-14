package engine

import (
	"errors"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/listener/sing_tun"
)

const residentCommand = `"D:\Apps\FlowLens.exe"`

func TestResidentLoginSnapshot(t *testing.T) {
	for _, entry := range []string{"manual", "system", "tun", "both", "stopped"} {
		t.Run(entry, func(t *testing.T) {
			e, store, prior := fakeWindowsEngine(t)
			k := &testStartupStore{}
			e.preferredPort, e.preferredLAN = 17891, true
			if err := e.storePreference(lanFile, true); err != nil {
				t.Fatal(err)
			}
			e.proxyPort.Store(24080)
			e.https.Enabled = true
			e.capture.Store(&Capture{Mode: "all"})
			switch entry {
			case "system", "both":
				if err := e.setSystem(true); err != nil {
					t.Fatal(err)
				}
			case "stopped":
				e.listener = nil
				e.proxyPort.Store(0)
			}
			if entry == "tun" || entry == "both" {
				e.platform.tun = &sing_tun.Listener{}
			}
			if err := e.configureStartupValue(k, residentCommand, true); err != nil {
				t.Fatal(err)
			}
			next := &Engine{home: e.home, preferredPort: readPreferredPort(e.home), preferredLAN: readLAN(e.home), platform: platformState{proxy: store}}
			next.loadResident()
			p := next.resident.prefs
			if k.value != residentCommand || !p.Remember || p.Running != (entry != "stopped") {
				t.Fatalf("startup snapshot %+v", p)
			}
			if !p.Running {
				next.recoverNetwork()
				if p.Port != 0 || p.Fingerprint != "" || next.listener != nil {
					t.Fatal("enabling startup started a stopped proxy")
				}
				return
			}
			if p.Entry != entry || p.Port != 24080 {
				t.Fatalf("unexpected endpoint %+v", p)
			}
			if port, lan := next.rememberedEndpoint(); port != 24080 || !lan {
				t.Fatal("did not restore the actual port and persisted LAN preference")
			}
			if err := e.storePreference(lanFile, false); err != nil {
				t.Fatal(err)
			}
			next.preferredLAN = readLAN(e.home)
			if _, lan := next.rememberedEndpoint(); lan {
				t.Fatal("restored a stale LAN permission")
			}
			if entry == "manual" {
				// A fake active listener lets the normal remember path run without
				// opening real TCP/UDP sockets.
				next.listener = e.listener
				next.recoverNetwork()
				if next.https.Enabled || next.capture.Load() != nil {
					t.Fatal("startup restored privileged capture")
				}
			} else {
				if p.Fingerprint != prior.fingerprint() {
					t.Fatal("missing system proxy safeguard")
				}
				other := "other.invalid:8123"
				store.state.Values["ProxyServer"] = &other
				writes := len(store.writes)
				if next.verifySystemResume(p) == nil || next.resident.prefs.Running || len(store.writes) != writes {
					t.Fatal("resumed after another program changed the proxy")
				}
			}
		})
	}
}

func TestResidentLoginOptOutPersists(t *testing.T) {
	e, _, _ := fakeWindowsEngine(t)
	k := &testStartupStore{}
	for _, enabled := range []bool{true, false} {
		if err := e.configureStartupValue(k, residentCommand, enabled); err != nil || !e.resident.prefs.Remember {
			t.Fatal("login disable must preserve independent remember setting", err)
		}
	}
	w := httptest.NewRecorder()
	e.residentAPI(w, httptest.NewRequest("POST", "/flowlens/resident", strings.NewReader(`{"action":"settings","remember":false}`)))
	if w.Code != 200 {
		t.Fatal(w.Body.String())
	}
	e.resident = residentState{}
	e.loadResident()
	if err := e.configureStartupValue(k, residentCommand, true); err != nil {
		t.Fatal(err)
	}
	if k.value != residentCommand || e.resident.prefs.Remember || e.resident.prefs.Running {
		t.Fatal("login startup silently undid remember opt-out")
	}
}

func TestResidentExplicitStopSurvivesRestart(t *testing.T) {
	failed := errors.New("simulated pending cleanup")
	for _, stopErr := range []error{nil, failed} {
		e, _, _ := fakeWindowsEngine(t)
		if err := e.configureStartupValue(&testStartupStore{}, residentCommand, true); err != nil {
			t.Fatal(err)
		}
		if err := e.trackResident("/flowlens/stop", stopErr); err != stopErr {
			t.Fatal(err)
		}
		next := &Engine{home: e.home}
		next.loadResident()
		p := next.resident.prefs
		if !p.Remember || p.Running || p.Port != 0 || p.Fingerprint != "" || next.canAutoResume() {
			t.Fatalf("explicit stop lost after restart %+v", p)
		}
	}
}

type changedStartupStore struct{ testStartupStore }

func (k *changedStartupStore) SetStringValue(name, value string) error {
	k.value = `"E:\Other\FlowLens.exe"`
	return nil
}

func TestResidentLoginRollback(t *testing.T) {
	e, _, _ := fakeWindowsEngine(t)
	// Make committing resident.json fail without changing directory permissions.
	if err := os.Mkdir(filepath.Join(e.home, residentFile), 0700); err != nil {
		t.Fatal(err)
	}
	for _, old := range []string{"", `"D:\Apps\procs.exe"`, residentCommand, `"D:\Other\FlowLens.exe"`} {
		k := &testStartupStore{value: old}
		if e.configureStartupValue(k, residentCommand, true) == nil || k.value != old || e.resident.prefs.Remember {
			t.Fatal("partial startup change", old)
		}
	}
	changed := &changedStartupStore{}
	if e.configureStartupValue(changed, residentCommand, true) == nil || changed.value != `"E:\Other\FlowLens.exe"` {
		t.Fatal("rollback overwrote an external change")
	}
}

func TestResidentLegacyPortAndBlockedPortChange(t *testing.T) {
	e, _, _ := fakeWindowsEngine(t)
	e.listener = nil
	e.preferredPort = 17891
	e.resident.prefs = residentPrefs{Remember: true, Running: true, Entry: "manual"}
	if port, lan := e.rememberedEndpoint(); port != 17891 || lan {
		t.Fatal("unexpected legacy endpoint", port, lan)
	}
	e.resident.prefs.Port = 9000
	e.preferredPort = 25000
	if err := e.trackResident("/flowlens/port", nil); err != nil {
		t.Fatal(err)
	}
	e.resident = residentState{}
	e.loadResident()
	if e.resident.prefs.Port != 25000 || e.listener != nil {
		t.Fatal("new preferred port lost or listener unexpectedly opened")
	}
}
