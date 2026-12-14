package engine

import (
	"bufio"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"runtime"
	"strings"
	"testing"
	"time"

	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

func TestTLSOwner(t *testing.T) {
	for _, name := range []string{"", "UID 10000", "bad\x00name.test", "app.test/other", "app..test", "app." + strings.Repeat("a", 252)} {
		s := source{androidTun: true, md: &C.Metadata{Process: name}}
		if owner, scoped := s.FlowLensTLSOwner(); !scoped || owner != "" {
			t.Fatalf("invalid app identity %q", name)
		}
	}
	s := source{md: &C.Metadata{Process: "browser.exe"}}
	if owner, scoped := s.FlowLensTLSOwner(); scoped || owner != "" {
		t.Fatal("desktop client acquired an Android identity")
	}
}

// Use the real transparent listener, a loopback HTTPS server and two distinct
// trust stores. Only the Android socket attribution is simulated.
func testAndroidClientTrust(t *testing.T, e *Engine, api func(string, string, string, int) string, dst string, upstream *x509.CertPool) {
	const trusted = "dev.example.browser"
	const rejected = "dev.example.native"
	const bypass = "/api/tun/decrypt-bypass"
	addr := netip.MustParseAddrPort(dst)
	host := fmt.Sprintf("localhost:%d", addr.Port())
	before, settings := *e.capture.Load(), e.https
	defer func() {
		e.app.Engine.ClearBypass()
		if err := e.applyCapture(before, settings); err != nil {
			t.Error(err)
		}
	}()
	if err := e.applyCapture(Capture{Mode: "scope", Hosts: []string{"localhost"}}, HTTPSSettings{Enabled: true, Mode: "allow", Allow: []string{"localhost"}}); err != nil {
		t.Fatal(err)
	}
	debug := x509.NewCertPool()
	debug.AddCert(e.app.Engine.CA().GetCA())
	run := func(app, want string, trust *x509.CertPool) {
		t.Helper()
		md := &C.Metadata{Type: C.TUN, NetWork: C.TCP, SrcIP: netip.MustParseAddr("192.0.2.8"), SrcPort: 24012,
			Process: app, SniffHost: "localhost", DstIP: addr.Addr(), DstPort: addr.Port()}
		previousID := e.history.next.Load()
		conn, ingress := net.Pipe()
		defer conn.Close()
		conn.SetDeadline(time.Now().Add(6 * time.Second))
		done := make(chan struct{})
		go func() {
			defer close(done)
			defer ingress.Close()
			if runtime.GOOS == "android" {
				if !e.inspect(ingress, md, tunnel.Proxies()["DIRECT"], nil) {
					t.Error("Android did not capture the selected host")
				}
				return
			}
			// Desktop tests supply the Android attribution flag at the listener boundary.
			src := source{androidTun: true, md: md, id: e.history.next.Add(1), endpoint: "192.0.2.8:24012", diag: &e.diagnostics}
			e.app.Engine.Listener().ServeTransparent(incoming{ingress, src, endpoint(dst)})
		}()
		client := tls.Client(conn, &tls.Config{RootCAs: trust, ServerName: "localhost", NextProtos: []string{"http/1.1"}})
		err := client.Handshake()
		if want == "client_rejected" {
			var certErr *tls.CertificateVerificationError
			if !errors.As(err, &certErr) {
				t.Fatalf("%s should reject this chain, got %v", app, err)
			}
		} else {
			if err != nil {
				t.Fatalf("%s expected %s: %v", app, want, err)
			}
			if _, err := fmt.Fprintf(client, "GET /probe HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n", host); err != nil {
				t.Fatal(err)
			}
			resp, err := http.ReadResponse(bufio.NewReader(client), nil)
			if err != nil {
				t.Fatal(err)
			}
			body, err := io.ReadAll(resp.Body)
			resp.Body.Close()
			if err != nil || resp.StatusCode != 200 || string(body) != "ok" {
				t.Fatalf("%s: %d %q, %v", app, resp.StatusCode, body, err)
			}
		}
		conn.Close()
		select {
		case <-done:
		case <-time.After(3 * time.Second):
			t.Fatal("transparent connection is still running")
		}
		rows := e.diagnosticsList().([]tlsDiagnostic)
		process := app
		if strings.HasPrefix(app, "UID ") {
			process = ""
		}
		if len(rows) == 0 || rows[0].route <= previousID || rows[0].Code != want || rows[0].Process != process || rows[0].Host != host {
			t.Fatalf("expected %s for %s, got %+v", want, app, rows)
		}
	}
	run(trusted, "decrypted", debug)
	run(rejected, "client_rejected", upstream)
	run(rejected, "bypass", upstream)
	run(trusted, "decrypted", debug)
	run("UID 10000", "client_rejected", upstream)
	run(trusted, "decrypted", debug)
	list := api("GET", bypass, "", 200)
	if len(e.app.Engine.BypassHosts()) != 2 || !strings.Contains(list, rejected) || strings.Contains(list, "UID") || strings.Contains(list, "\\u0000") {
		t.Fatal("unexpected bypass records", list)
	}
	api("DELETE", bypass+"/"+host, "", 200)
	if len(e.app.Engine.BypassHosts()) != 0 {
		t.Fatal("retry did not clear all matching application records")
	}
	run(rejected, "decrypted", debug)
}
