package engine

import (
	"encoding/json"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestReconnectLinkChangesAndWake(t *testing.T) {
	var l reconnectState
	now := time.Now()
	wifi := linkObservation{known: true, online: true, kind: "Wi-Fi", identity: [32]byte{1}}
	if l.observe(now, wifi, false) {
		t.Fatal("initial state is not a change")
	}
	if !l.observe(now, wifi, true) || l.observe(now.Add(time.Second), wifi, true) {
		t.Fatal("wake must be coalesced")
	}
	if l.observe(now.Add(time.Second), linkObservation{}, true) || l.last != wifi {
		t.Fatal("temporary API failure lost healthy state")
	}
	switched := wifi
	switched.identity[0] = 2
	if !l.observe(now.Add(2*time.Second), switched, false) {
		t.Fatal("same transport, different route")
	}
	offline := linkObservation{known: true}
	if !l.observe(now.Add(3*time.Second), offline, false) || l.observe(now.Add(4*time.Second), offline, false) {
		t.Fatal("repeated outage")
	}
	if !l.observe(now.Add(5*time.Second), wifi, false) || l.changes != 3 {
		t.Fatal("did not refresh on reconnection")
	}
	b, _ := json.Marshal(l.report())
	if strings.Contains(string(b), "identity") || strings.Contains(string(b), "address") {
		t.Fatal("link identifiers in UI")
	}
}

func TestReconnectRetryBudget(t *testing.T) {
	var r startupRetry
	now := time.Now()
	if r.take(now, true) {
		t.Fatal("wake armed retry")
	}
	r.arm(now)
	if r.take(now, false) {
		t.Fatal("retried too early")
	}
	for i, d := range []time.Duration{3, 10, 25, 60} {
		now = now.Add(d * time.Second)
		if !r.take(now, false) || r.used != i+1 {
			t.Fatal(r)
		}
	}
	if r.armed() || r.take(now.Add(time.Hour), true) {
		t.Fatal("exhausted retry resumed")
	}
	r.arm(now)
	if !r.take(now, true) {
		t.Fatal("new network must be processed without waiting")
	}
	r.cancel()
	if r.take(now.Add(time.Hour), true) {
		t.Fatal("user cancellation ignored")
	}
}

func TestReconnectUnderlayDNS(t *testing.T) {
	got := underlayServers("192.168.2.1 192.168.2.1 127.0.0.1 0.0.0.0 172.22.44.2 fd42:7072::2 ::ffff:172.22.44.1 ::1 fe80::a%iface invalid:53 https://private.example 2001:db8::1")
	if !slices.Equal(got, []string{"192.168.2.1:53", "[2001:db8::1]:53"}) {
		t.Fatal(got)
	}
	if len(underlayServers(strings.Repeat("1.1.1.1 ", 600))) != 0 {
		t.Fatal("oversize callback")
	}
}
