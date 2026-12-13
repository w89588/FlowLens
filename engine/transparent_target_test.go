//go:build windows

package engine

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/mintfog/sniffy/capture/types"
)

// Feed a transparent TCP connection into the same Mihomo handler used by
// sing-tun while an HTTP proxy request is in flight. No host route changes.
func testConcurrentInbounds(t *testing.T, e *Engine, call func(string) string) {
	var count atomic.Int32
	arrived := make(chan struct{}, 2)
	release := make(chan struct{})
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if count.Add(1) <= 2 {
			arrived <- struct{}{}
			<-release
		}
		io.WriteString(w, r.URL.Path)
	}))
	defer origin.Close()
	unblock := sync.OnceFunc(func() { close(release) })
	defer unblock()
	e.health.clearRecent()
	defer e.health.clearRecent()
	httpBody := make(chan string, 1)
	go func() { httpBody <- call(origin.URL + "/proxy") }()
	addr := netip.MustParseAddrPort(origin.Listener.Addr().String())
	md := &C.Metadata{Type: C.TUN, NetWork: C.TCP, SrcIP: netip.MustParseAddr("192.0.2.5"), SrcPort: 24301,
		DstIP: addr.Addr(), DstPort: addr.Port(), Process: "sample.exe"}
	client, inbound := net.Pipe()
	defer client.Close()
	client.SetDeadline(time.Now().Add(6 * time.Second))
	go tunnel.Tunnel.HandleTCPConn(inbound, md)
	if _, err := fmt.Fprintf(client, "GET /tun HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n", addr); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		select {
		case <-arrived:
		case <-time.After(4 * time.Second):
			t.Fatal("concurrent requests did not reach the local origin")
		}
	}
	_, rows := e.health.dashboardConnections()
	kinds := map[string]int{}
	for _, row := range rows {
		kinds[row.Inbound+"/"+row.Network]++
	}
	if len(rows) != 2 || kinds["HTTP/TCP"] != 1 || kinds["TUN/TCP"] != 1 {
		t.Fatalf("unexpected inbounds %v", kinds)
	}
	unblock()
	resp, err := http.ReadResponse(bufio.NewReader(client), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(resp.Body)
	if err != nil || string(b) != "/tun" || <-httpBody != "/proxy" || count.Load() != 2 {
		t.Fatal("response crossed inbounds or origin received duplicate traffic", err)
	}
	if _, n := e.app.Service.Sessions(1, 10); n != 0 {
		t.Fatalf("unexpected capture, got %d sessions", n)
	}
}

// Reproduce an Android app connecting to an IP with its own HTTP Host.
// The hostname is deliberately unresolvable outside that app.
func testTransparentTarget(t *testing.T, e *Engine) {
	before, settings := *e.capture.Load(), e.https
	defer func() {
		if err := e.applyCapture(before, settings); err != nil {
			t.Error(err)
		}
	}()
	const host = "lan.flowlens.test"
	if err := e.applyCapture(Capture{Mode: "scope", Hosts: []string{host}}, defaultHTTPS()); err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, r.Host)
	}))
	defer server.Close()
	addr := netip.MustParseAddrPort(server.Listener.Addr().String())
	authority := fmt.Sprintf("%s:%d", host, addr.Port())
	md := &C.Metadata{Type: C.TUN, NetWork: C.TCP, SrcIP: netip.MustParseAddr("192.0.2.4"), SrcPort: 24005,
		DstIP: addr.Addr(), DstPort: addr.Port(), SniffHost: host, Process: "dev.flowlens.test"}
	client, ingress := net.Pipe()
	defer client.Close()
	client.SetDeadline(time.Now().Add(6 * time.Second))
	done := make(chan bool, 1)
	go func() {
		defer ingress.Close()
		done <- e.inspect(ingress, md, tunnel.Proxies()["DIRECT"], nil)
	}()
	if _, err := fmt.Fprintf(client, "GET /probe HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n", authority); err != nil {
		t.Fatal(err)
	}
	resp, err := http.ReadResponse(bufio.NewReader(client), nil)
	if err != nil {
		t.Fatal(err)
	}
	body, err := io.ReadAll(resp.Body)
	resp.Body.Close()
	client.Close()
	if err != nil || resp.StatusCode != 200 || string(body) != authority {
		t.Fatalf("transparent destination: %d %s (%v)", resp.StatusCode, body, err)
	}
	select {
	case captured := <-done:
		if !captured {
			t.Fatal("scope missed sniffed host")
		}
	case <-time.After(3 * time.Second):
		t.Fatal("transparent connection did not close")
	}
	// An explicit rewrite or proxy hop must still go through the new
	// target's rules, never through the original app socket.
	const blocked = "blocked.test:80"
	base := types.WithOrigin(context.Background(), source{md: md, id: e.history.next.Add(1)}, "")
	for name, ctx := range map[string]context.Context{
		"rewrite":           types.WithOriginalDst(base, authority, addr.String()),
		"proxy":             types.WithoutDialPin(types.WithOriginalDst(base, blocked, addr.String())),
		"mismatched socket": types.WithOriginalDst(base, blocked, "127.0.0.1:443"),
	} {
		conn, err := e.dial(ctx, "tcp", blocked)
		if conn != nil {
			conn.Close()
		}
		if err == nil || err.Error() != "REJECT" {
			t.Fatalf("%s ignored rewritten destination, err=%v", name, err)
		}
	}
	t.Run("loop-guard", func(t *testing.T) { testTransparentLoopGuard(t, e) })
	for _, row := range e.history.list(20) {
		if row.Host == host && row.Target == addr.String() && row.IP == addr.Addr().String() &&
			row.Flow != "" && row.Error == "" && len(row.Chain) != 0 && row.Chain[0] == "DIRECT" {
			return
		}
	}
	t.Fatal("missing route with original destination and sniffed host")
}

func testTransparentLoopGuard(t *testing.T, e *Engine) {
	md := &C.Metadata{DstIP: netip.MustParseAddr("127.0.0.1"), DstPort: uint16(e.proxyPort.Load())}
	ctx := types.WithOriginalDst(context.Background(), "loop.test:80", md.RemoteAddress())
	ctx = types.WithOrigin(ctx, source{md: md}, "test")
	if _, err := e.dial(ctx, "tcp", "loop.test:80"); err == nil || err.Error() != "已阻止代理回环" {
		t.Fatalf("unexpected loop result: %v", err)
	}
}
