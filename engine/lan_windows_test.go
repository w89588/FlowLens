package engine

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter/inbound"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/listener/sing_tun"
)

type mockMixedListener struct {
	address string
	closed  bool
}

func (m *mockMixedListener) Close() error       { m.closed = true; return nil }
func (m *mockMixedListener) Address() string    { return m.address }
func (m *mockMixedListener) RawAddress() string { return m.address }

func localDashboardCall(t *testing.T, e *Engine, path, method, body string, remote bool, code int) map[string]any {
	t.Helper()
	w := httptest.NewRecorder()
	e.dispatch(w, httptest.NewRequest(method, path, strings.NewReader(body)), remote)
	if w.Code != code {
		t.Fatalf("%s returned status %d", path, w.Code)
	}
	if code != 200 {
		return nil
	}
	var result struct{ Data map[string]any }
	if json.Unmarshal(w.Body.Bytes(), &result) != nil {
		t.Fatal("malformed local response")
	}
	return result.Data
}

func TestDashboardLocalPreferences(t *testing.T) {
	e := &Engine{home: t.TempDir(), library: newLibrary()}
	for _, path := range []string{"/flowlens/dashboard", "/flowlens/theme", "/flowlens/lan"} {
		for _, method := range []string{"GET", "POST"} {
			localDashboardCall(t, e, path, method, `{"enabled":true}`, true, 403)
		}
	}
	localDashboardCall(t, e, "/flowlens/lan", "GET", "", false, 405)
	localDashboardCall(t, e, "/flowlens/theme", "GET", "", false, 405)
	localDashboardCall(t, e, "/flowlens/dashboard", "POST", "", false, 405)
	status := func(remote bool) map[string]any {
		return localDashboardCall(t, e, "/flowlens/status", "GET", "", remote, 200)
	}
	if s := status(false); s["theme"] != "system" || s["lan"] != false || s["preferredLan"] != false {
		t.Fatal("unsafe preference defaults")
	}
	if readTheme(e.home) != "system" || readLAN(e.home) {
		t.Fatal("invalid missing file defaults")
	}
	for _, mode := range []string{"dark", "light", "system", "dark"} {
		if v := localDashboardCall(t, e, "/flowlens/theme", "POST", `{"mode":"`+mode+`"}`, false, 200); v["theme"] != mode || readTheme(e.home) != mode || status(false)["theme"] != mode {
			t.Fatal("theme not shared or saved")
		}
	}
	for _, invalid := range []string{"{}", `{"mode":"blue"}`, `{"mode":"dark","token":"do-not-show"}`, `{"mode":"dark"}{}`} {
		localDashboardCall(t, e, "/flowlens/theme", "POST", invalid, false, 400)
	}
	for _, invalid := range []string{"{}", `{"enabled":null}`, `{"enabled":"true"}`, `{"enabled":true,"extra":1}`, `{"enabled":true} []`} {
		localDashboardCall(t, e, "/flowlens/lan", "POST", invalid, false, 400)
	}
	if e.listener != nil || readLAN(e.home) || readTheme(e.home) != "dark" {
		t.Fatal("invalid request changed preferences")
	}
	v := localDashboardCall(t, e, "/flowlens/lan", "POST", `{"enabled":true}`, false, 200)
	if v["lan"] != false || v["preferredLan"] != true || !readLAN(e.home) || e.listener != nil {
		t.Fatal("changing preferences while stopped opened listener")
	}
	remote := status(true)
	for _, key := range []string{"lan", "preferredLan", "theme", "lanIP", "profile"} {
		if _, ok := remote[key]; ok {
			t.Errorf("remote status exposed %s", key)
		}
	}
	for _, file := range []string{themeFile, lanFile} {
		if err := os.WriteFile(filepath.Join(e.home, file), []byte("{bad json"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if readTheme(e.home) != "system" || readLAN(e.home) {
		t.Fatal("invalid preferences did not fail closed")
	}
}

func TestLANHandoffPreservesEntry(t *testing.T) {
	for _, entry := range []string{"system", "tun", "both", "manual"} {
		for _, stage := range []string{"ok", "tcp", "udp", "disk", "init"} {
			t.Run(entry+"/"+stage, func(t *testing.T) {
				e, system, _ := fakeWindowsEngine(t)
				if entry == "system" || entry == "both" {
					e.platform.system = true
				}
				if entry == "tun" || entry == "both" {
					e.platform.tun = &sing_tun.Listener{}
				}
				tun := e.platform.tun
				tcp, udp := &mockMixedListener{address: "127.0.0.1:17891"}, &mockMixedListener{address: "127.0.0.1:17891"}
				e.listener, e.udp = tcp, udp
				e.addr = "127.0.0.1:30000"
				e.apiPort.Store(30000)
				since := time.Now().Add(-time.Hour)
				e.dashboard.started = since
				scope := &Capture{Mode: "scope", Apps: []string{"fixture.exe"}}
				e.capture.Store(scope)
				e.https.Enabled = true
				if stage == "disk" {
					if err := os.Mkdir(filepath.Join(e.home, lanFile), 0700); err != nil {
						t.Fatal(err)
					}
				}
				calls := 0
				bind := func(port int, lan bool, persist func() error) (C.Listener, C.Listener, error) {
					calls++
					if !tcp.closed || !udp.closed || port != 17891 {
						t.Fatal("old pair retained or port changed")
					}
					addr := "127.0.0.1:17891"
					if lan {
						addr = "0.0.0.0:17891"
						if stage == "tcp" || stage == "udp" {
							return nil, nil, errors.New("mock port occupied")
						}
					}
					if persist != nil {
						if err := persist(); err != nil {
							return nil, nil, err
						}
					}
					if lan && stage == "init" {
						return nil, nil, errors.New("mock initialization failed")
					}
					return &mockMixedListener{address: addr}, &mockMixedListener{address: addr}, nil
				}
				err := e.changeLAN(true, bind)
				want := stage == "ok"
				if (err == nil) != want || e.lanActive() != want || e.preferredLAN != want || readLAN(e.home) != want || e.listener == nil || e.udp == nil || e.listener.Address() != e.udp.Address() || calls != map[bool]int{true: 1, false: 2}[want] {
					t.Fatalf("handoff failed: %v", err)
				}
				if want {
					if err := e.changeLAN(false, bind); err != nil || e.lanActive() || readLAN(e.home) || e.listener.Address() != tcp.Address() {
						t.Fatalf("failed to return to loopback: %v", err)
					}
				}
				if e.activeEntry().mode() != entry || len(system.writes) != 0 || e.platform.tun != tun || e.capture.Load() != scope || !e.https.Enabled || e.dashboard.started != since || e.proxyPort.Load() != 17891 || e.addr != "127.0.0.1:30000" || e.apiPort.Load() != 30000 {
					t.Fatal("listener update changed an independent subsystem")
				}
			})
		}
	}
}

type mockBoundTCP struct {
	net.Listener
	closed bool
}

func (l *mockBoundTCP) Close() error { l.closed = true; return nil }

type mockBoundUDP struct {
	net.PacketConn
	closed bool
}

func (l *mockBoundUDP) Close() error { l.closed = true; return nil }

type mockBinder struct {
	tcp     mockBoundTCP
	udp     mockBoundUDP
	failUDP bool
}

func (l *mockBinder) Listen(_ context.Context, network, addr string) (net.Listener, error) {
	if network != "tcp4" || addr != "0.0.0.0:22222" {
		return nil, errors.New("unexpected address")
	}
	return &l.tcp, nil
}
func (l *mockBinder) ListenPacket(_ context.Context, network, addr string) (net.PacketConn, error) {
	if l.failUDP || network != "udp4" || addr != "0.0.0.0:22222" {
		return nil, errors.New("UDP blocked")
	}
	return &l.udp, nil
}
func TestLANPreparePair(t *testing.T) {
	for _, fail := range []bool{true, false} {
		lc := &mockBinder{failUDP: fail}
		saved := false
		_, _, err := bindProxyWithConfig(lc, 22222, true, func() error { saved = true; return errors.New("mock disk full") })
		if err == nil || saved == fail || !lc.tcp.closed || lc.udp.closed == fail {
			t.Fatalf("failed bind leaked a socket or attempted early activation: %v", err)
		}
	}
}

func TestLANHandoffUnrecoverablePortConflict(t *testing.T) {
	e, system, _ := fakeWindowsEngine(t)
	e.listener = &mockMixedListener{address: "127.0.0.1:17891"}
	e.udp = &mockMixedListener{address: "127.0.0.1:17891"}
	tun := &sing_tun.Listener{}
	e.platform.tun = tun
	scope := &Capture{Mode: "scope", Apps: []string{"fixture.exe"}}
	e.capture.Store(scope)
	err := e.changeLAN(true, func(_ int, _ bool, _ func() error) (C.Listener, C.Listener, error) {
		return nil, nil, errors.New("mock conflict on both interfaces")
	})
	if err == nil || !strings.Contains(err.Error(), "恢复失败") || e.listener != nil || e.udp != nil || e.proxyPort.Load() != 0 || e.lanActive() || readLAN(e.home) || e.platform.tun != tun || len(system.writes) != 0 || e.capture.Load() != scope {
		t.Fatal("double bind failure concealed the stopped listener or interfered with an independent subsystem")
	}
}

func TestLANSourceAllowlist(t *testing.T) {
	original := inbound.AllowedIPs()
	inbound.SetAllowedIPs(proxySourcePrefixes())
	defer inbound.SetAllowedIPs(original)
	for addr, allowed := range map[string]bool{"127.0.0.1": true, "::1": true, "10.0.0.2": true, "192.168.1.7": true, "172.16.0.1": true, "172.31.255.254": true, "172.32.0.1": false, "169.254.1.1": false, "100.64.0.1": false, "203.0.113.1": false, "2001:db8::1": false} {
		for _, a := range []net.Addr{&net.TCPAddr{IP: net.ParseIP(addr), Port: 7000}, &net.UDPAddr{IP: net.ParseIP(addr), Port: 7000}} {
			// Despite the historic method name, true permits the inbound.
			if inbound.IsRemoteAddrDisAllowed(a) != allowed {
				t.Errorf("source filter mismatch for %s", addr)
			}
		}
	}
}
