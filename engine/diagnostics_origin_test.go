//go:build windows

package engine

import (
	"crypto/tls"
	"crypto/x509"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/mintfog/sniffy/ca"
)

// A request that reaches the proxy but fails verification on the second TLS
// leg must never be labeled a client rejection or a successful HTTP exchange.
func testOriginDiagnostic(t *testing.T, e *Engine, proxy *url.URL) {
	const sni = "origin-diagnostic.test"
	before, settings := *e.capture.Load(), e.https
	defer func() {
		if err := e.applyCapture(before, settings); err != nil {
			t.Error(err)
		}
		e.clearDiagnostics()
		e.app.Service.ClearSessions()
	}()
	e.clearDiagnostics()
	if err := e.applyCapture(Capture{Mode: "all"}, HTTPSSettings{Enabled: true, Mode: "allow", Allow: []string{sni}}); err != nil {
		t.Fatal(err)
	}

	c, err := ca.NewInMemorySelfSignedCA()
	if err != nil {
		t.Fatal(err)
	}
	leaf, err := c.IssueCert("localhost")
	if err != nil {
		t.Fatal(err)
	}
	var hits atomic.Int32
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		w.WriteHeader(http.StatusOK)
	}))
	server.TLS = &tls.Config{Certificates: []tls.Certificate{*leaf}}
	server.Config.ErrorLog = log.New(io.Discard, "", 0)
	server.StartTLS()
	defer server.Close()
	if !strings.HasPrefix(server.URL, "https://127.0.0.1:") {
		t.Fatal("loopback required")
	}

	// Only the synthetic client trusts the proxy. The outbound trust policy
	// and OS certificate store stay exactly as configured.
	roots := x509.NewCertPool()
	roots.AddCert(e.app.Engine.CA().GetCA())
	client := &http.Client{Transport: &http.Transport{
		Proxy: http.ProxyURL(proxy), DisableKeepAlives: true,
		TLSClientConfig: &tls.Config{RootCAs: roots, ServerName: sni},
	}, Timeout: 8 * time.Second}
	r, err := client.Get(server.URL + "/probe?fixture=local")
	if err != nil {
		t.Fatal(err)
	}
	r.Body.Close()
	if r.StatusCode != http.StatusBadGateway || hits.Load() != 0 {
		t.Fatalf("status %d, origin received %d requests", r.StatusCode, hits.Load())
	}
	_, port, _ := net.SplitHostPort(server.Listener.Addr().String())
	rows := e.diagnosticsList().([]tlsDiagnostic)
	if len(rows) != 1 || rows[0].Code != "origin_cert" || rows[0].Host != net.JoinHostPort(sni, port) {
		t.Fatalf("unexpected TLS result: %+v", rows)
	}
	for _, route := range e.annotateTLS(e.history.list(20)) {
		if route.ID == rows[0].route && route.TLS == rows[0].Reason && route.Capture {
			return
		}
	}
	t.Fatal("missing TLS outcome on the captured route")
}
