package engine

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/listener/mixed"
)

type fakeProxy struct {
	state      previousProxy
	fail       string
	unreadable bool
	writes     []string
}

func (p *fakeProxy) read() (previousProxy, error) {
	if p.unreadable {
		return previousProxy{}, errors.New("simulated access denied")
	}
	data, _ := json.Marshal(p.state)
	var result previousProxy
	if err := json.Unmarshal(data, &result); err != nil {
		return result, err
	}
	return result, nil
}

func (p *fakeProxy) assign(key string, v previousProxy) error {
	if p.fail == key {
		return errors.New("simulated partial write")
	}
	p.writes = append(p.writes, key)
	switch key {
	case "ProxyEnable":
		p.state.Enabled = v.Enabled
	case "AutoDetect":
		p.state.AutoDetect = v.AutoDetect
	default:
		p.state.Values[key] = v.Values[key]
	}
	return nil
}
func (p *fakeProxy) refresh() {}

func fakeWindowsEngine(t *testing.T) (*Engine, *fakeProxy, previousProxy) {
	t.Helper()
	auto := true
	old := uint64(0)
	remote := "old.invalid:3128"
	bypass := "example.invalid"
	config := "https://example.invalid/config.pac"
	f := &fakeProxy{state: previousProxy{Version: 2, Enabled: &old, AutoDetect: &auto, Values: map[string]*string{
		"ProxyServer": &remote, "ProxyOverride": &bypass, "AutoConfigURL": &config,
	}}}
	previous, _ := f.read()
	e := &Engine{home: t.TempDir(), listener: &mixed.Listener{}, platform: platformState{proxy: f}}
	e.proxyPort.Store(17891)
	return e, f, previous
}

func TestResidentRestoreRetry(t *testing.T) {
	for _, key := range []string{"ProxyEnable", "ProxyOverride", "AutoDetect", "AutoConfigURL", "ProxyServer"} {
		t.Run(key, func(t *testing.T) {
			e, f, previous := fakeWindowsEngine(t)
			if err := e.setSystem(true); err != nil {
				t.Fatal(err)
			}
			f.fail = key
			if err := e.stopNetwork(); err == nil || e.listener == nil || e.proxyPort.Load() != 17891 || !e.resident.recovery {
				t.Fatal("stop discarded live port", err)
			}
			if _, err := os.Stat(filepath.Join(e.home, savedProxyFile)); err != nil {
				t.Fatal(err)
			}
			if err := e.switchEntry("tun"); err == nil || !strings.Contains(err.Error(), "恢复") {
				t.Fatal("unexpected TUN transition", err)
			}
			f.fail = ""
			if err := e.setSystem(false); err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(f.state, previous) || e.platform.system || e.resident.recovery || e.resident.recoveryError != "" {
				t.Fatal("did not restore previous Windows settings")
			}
			if _, err := os.Stat(filepath.Join(e.home, savedProxyFile)); !os.IsNotExist(err) {
				t.Fatal("journal retained after success")
			}
		})
	}
}

func TestResidentSetRollback(t *testing.T) {
	for _, key := range []string{"ProxyEnable", "ProxyOverride", "AutoDetect", "AutoConfigURL", "ProxyServer"} {
		t.Run(key, func(t *testing.T) {
			e, f, prior := fakeWindowsEngine(t)
			f.fail = key
			if err := e.setSystem(true); err == nil {
				t.Fatal("expected failure")
			}
			if e.platform.system || e.resident.recovery || !reflect.DeepEqual(f.state, prior) {
				t.Fatal("partial write remained")
			}
		})
	}
}

func TestResidentKeepsThirdParty(t *testing.T) {
	for _, key := range []string{"ProxyOverride", "AutoConfigURL", "ProxyServer"} {
		t.Run(key, func(t *testing.T) {
			e, f, _ := fakeWindowsEngine(t)
			if err := e.setSystem(true); err != nil {
				t.Fatal(err)
			}
			changed := "third-party.invalid"
			f.state.Values[key] = &changed
			f.writes = nil
			if err := e.setSystem(false); err != nil {
				t.Fatal(err)
			}
			if *f.state.Values[key] != changed {
				t.Fatal("overwrote third-party setting")
			}
			if key == "ProxyServer" && len(f.writes) > 0 {
				t.Fatal("modified changed endpoint", f.writes)
			}
		})
	}
}

func TestResidentFailedReadIsNotLossOfOwnership(t *testing.T) {
	e, f, prior := fakeWindowsEngine(t)
	if err := e.setSystem(true); err != nil {
		t.Fatal(err)
	}
	f.unreadable = true
	if err := e.setSystem(false); err == nil || !e.resident.recovery || !e.platform.system {
		t.Fatal("read failure dropped ownership")
	}
	f.unreadable = false
	if err := e.retryResident(); err != nil || !reflect.DeepEqual(prior, f.state) {
		t.Fatal("retry did not work", err)
	}
}

func TestResidentOptInAndThirdPartyChange(t *testing.T) {
	e, f, _ := fakeWindowsEngine(t)
	call := func(json string, want int) {
		t.Helper()
		w := httptest.NewRecorder()
		e.residentAPI(w, httptest.NewRequest("POST", "/procs/resident", strings.NewReader(json)))
		if w.Code != want {
			t.Fatalf("got %d want %d: %s", w.Code, want, w.Body.String())
		}
	}
	call(`{"action":"settings","remember":true}`, 400)
	call(`{"action":"freePort"}`, 400)
	call(`{"action":"settings","hide":true}`, 200)
	if !e.resident.prefs.Hide || e.resident.prefs.Remember {
		t.Fatal("unexpected network consent")
	}
	if err := e.setSystem(true); err != nil {
		t.Fatal(err)
	}
	call(`{"action":"settings","remember":true,"confirm":true}`, 200)
	p := e.resident.prefs
	if !p.Running || p.Entry != "system" || p.Fingerprint == "" {
		t.Fatal("missing opt-in settings")
	}
	if err := e.setSystem(false); err != nil {
		t.Fatal(err)
	}
	if err := e.verifySystemResume(p); err != nil {
		t.Fatal(err)
	}
	conflict := "other.invalid:3128"
	f.state.Values["ProxyServer"] = &conflict
	if err := e.verifySystemResume(p); err == nil || e.resident.prefs.Entry == "system" {
		t.Fatal("automatic takeover of changed endpoint")
	}
	call(`{"action":"settings","remember":false}`, 200)
	e.resident = residentState{}
	e.loadResident()
	if !e.resident.prefs.Hide || e.resident.prefs.Running || e.resident.prefs.Remember {
		t.Fatal("did not persist opt-out")
	}
}

func TestResidentPortError(t *testing.T) {
	e, _, _ := fakeWindowsEngine(t)
	err := fmt.Errorf("TCP 端口 %d 无法监听", 17891)
	if e.trackResident("/procs/start", err) != err || !e.resident.portConflict {
		t.Fatal("port issue not reported")
	}
	if e.trackResident("/procs/port", nil) != nil || e.resident.portConflict {
		t.Fatal("resolved issue still displayed")
	}
}
