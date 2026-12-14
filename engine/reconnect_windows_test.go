package engine

import (
	"errors"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestReconnectWindowsDefaults(t *testing.T) {
	adapters := map[uint32]linkAdapter{
		2: {kind: "Wi-Fi", metric4: 30, signature: "wifi"},
		3: {kind: "以太网", metric4: 10, signature: "wired"},
		4: {kind: "FlowLens", tunnel: true, ours: true},
	}
	routes := []linkRoute{{index: 2, metric: 10}, {index: 3, metric: 10}, {index: 4}}
	first := selectLink(adapters, routes, true)
	if !first.online || first.external || first.kind != "以太网" {
		t.Fatal(first)
	}
	routes[1].metric = 100
	second := selectLink(adapters, routes, true)
	if first == second || second.kind != "Wi-Fi" {
		t.Fatal(second)
	}
	adapters[2] = linkAdapter{kind: "Wi-Fi", signature: "wifi-other"}
	if selectLink(adapters, routes, true) == second {
		t.Fatal("DNS-only change missed")
	}
	if !selectLink(adapters, routes, false).external {
		t.Fatal("unexpected FlowLens adapter ignored")
	}
	if !selectLink(adapters, append(routes, linkRoute{index: 2, bits: 1}), true).external {
		t.Fatal("other VPN split default ignored")
	}
	if selectLink(adapters, []linkRoute{{index: 4}}, true).online {
		t.Fatal("tunnel cannot be its own uplink")
	}
}

func TestReconnectRequiresConsentAndUnchangedOwnership(t *testing.T) {
	for _, entry := range []string{"system", "tun", "both"} {
		e, store, prior := fakeWindowsEngine(t)
		e.listener = nil
		now := time.Now()
		e.resident.prefs = residentPrefs{Entry: entry, Remember: true, Running: true, Fingerprint: prior.fingerprint()}
		if !e.canAutoResume() {
			t.Fatal("valid startup blocked")
		}
		e.resident.prefs.Remember = false
		if e.canAutoResume() {
			t.Fatal("missing consent")
		}
		e.resident.prefs.Remember = true
		e.resident.stopPending = true
		if e.canAutoResume() {
			t.Fatal("stop overridden")
		}
		e.resident.stopPending = false
		e.resident.retry = true
		e.health.link.timer.arm(now)
		other := "other.invalid:1080"
		store.state.Values["ProxyServer"] = &other
		e.handleObservation(now, linkObservation{known: true, online: true}, false)
		if !e.resident.displaced || e.listener != nil || e.resident.prefs.Running || e.health.link.timer.armed() || len(store.writes) != 0 {
			t.Fatal("took over third party proxy")
		}
	}
}

func TestReconnectNeverReacquireAfterStopOrOtherVPN(t *testing.T) {
	e, f, _ := fakeWindowsEngine(t)
	e.listener = nil
	if !errors.Is(e.checkResumeLink(linkObservation{known: true, online: true, external: true}), errOtherTunnel) {
		t.Fatal("external tunnel accepted")
	}
	for _, operation := range []string{"/flowlens/entry", "/flowlens/port", "/flowlens/start", "/flowlens/stop"} {
		e.health.link.timer.arm(time.Now())
		_ = e.trackResident(operation, nil)
		if e.health.link.timer.armed() {
			t.Fatalf("manual action did not cancel %s", operation)
		}
	}
	e.resident.prefs = residentPrefs{Entry: "tun", Remember: true, Running: true}
	e.resident.retry = true
	for i := 0; i < 3; i++ {
		e.handleObservation(time.Now(), linkObservation{known: true, online: true}, true)
	}
	if e.listener != nil || len(f.writes) != 0 || !e.resident.retry {
		t.Fatal("ordinary wake silently launched a manual retry")
	}
}

func TestReconnectCancelOnlyCurrentStartup(t *testing.T) {
	e, f, _ := fakeWindowsEngine(t)
	e.listener = nil
	e.resident.prefs = residentPrefs{Remember: true, Running: true, Entry: "system"}
	e.resident.retry = true
	e.health.link.timer.arm(time.Now())
	w := httptest.NewRecorder()
	e.residentAPI(w, httptest.NewRequest("POST", "/flowlens/resident", strings.NewReader(`{"action":"cancelStartup"}`)))
	if w.Code != 200 || e.health.link.timer.armed() || e.resident.retry || !e.resident.prefs.Running || !e.resident.prefs.Remember || len(f.writes) != 0 {
		t.Fatal("cancel changed durable authorization or failed to cancel retry")
	}
}
