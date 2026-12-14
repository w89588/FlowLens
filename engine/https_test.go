//go:build windows

package engine

import (
	"bytes"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/mintfog/sniffy/ca"
	httpproc "github.com/mintfog/sniffy/capture/processors/http"
)

func TestHTTPSPreferences(t *testing.T) {
	home := t.TempDir()
	s, err := readHTTPS(home)
	if err != nil || s.Enabled || s.Mode != "allow" {
		t.Fatal("expected opt-in defaults")
	}
	for _, v := range []string{"", "*", "*.*", "https://host.test", "*.", "example.com:443", "u@site.test", "bad name", "..", "a..test", "*foo.test", "host/test", "*.127.0.0.1"} {
		if _, err := normalizeHosts([]string{v}); err == nil {
			t.Errorf("accepted %q", v)
		}
	}
	s = HTTPSSettings{Enabled: true, Mode: "deny", Deny: []string{" *.Example.COM.", "*.example.com", "127.0.0.1", "::1", "测试.example"}}
	s, err = s.normalized()
	if err != nil || !slices.Equal(s.Deny, []string{"*.example.com", "127.0.0.1", "::1", "xn--0zwm56d.example"}) {
		t.Fatalf("unexpected normalization: %+v %v", s, err)
	}
	if err = s.save(home); err != nil {
		t.Fatal(err)
	}
	check, err := readHTTPS(home)
	if err != nil || check.Enabled || check.Mode != s.Mode || !slices.Equal(s.Deny, check.Deny) {
		t.Fatalf("restart: %+v %v", check, err)
	}
	if err = os.WriteFile(filepath.Join(home, httpsFile), []byte(`{"enabled":true,"mode":"unknown"}`), 0600); err != nil {
		t.Fatal(err)
	}
	if v, err := readHTTPS(home); err == nil || v.Enabled || v.Mode != "allow" {
		t.Fatal("unsafe fallback")
	}
}

func testHTTPSControls(t *testing.T, e *Engine, api apiFunc, proxy *url.URL) {
	defer func() { e.applyCapture(Capture{Mode: "off"}, defaultHTTPS()); e.app.Engine.ClearBypass() }()
	for _, path := range []string{"/flowlens/ca", "/flowlens/ca/install", "/flowlens/https", "/flowlens/https/diagnostics", "/api/server-certs", "/api/tun/decrypt-bypass", "/api/tun/decrypt-bypass/localhost:443"} {
		api("GET", path, "", 401)
		for _, method := range []string{"GET", "POST", "DELETE"} {
			rec := httptest.NewRecorder()
			e.dispatch(rec, httptest.NewRequest(method, path, nil), true)
			if rec.Code != 403 {
				t.Errorf("paired %s %s status %d", method, path, rec.Code)
			}
		}
	}
	rec := httptest.NewRecorder()
	e.dispatch(rec, httptest.NewRequest("GET", "/flowlens/status", nil), true)
	if strings.Contains(rec.Body.String(), `"https":`) {
		t.Error("paired settings leaked")
	}
	api("GET", "/api/tun", "", 403)
	api("POST", "/api/certificate/export", "{}", 403)
	api("POST", "/flowlens/ca/install", `{"sha256":"wrong"}`, 400)
	report := api("GET", "/flowlens/ca", "", 200)
	if !strings.Contains(report, `"sha256"`) || !strings.Contains(report, `"valid":true`) || strings.Contains(report, "PRIVATE KEY") {
		t.Fatal("bad CA response")
	}
	const settings = "/flowlens/https"
	api("POST", settings, `{"mode":"allow","enabled":false}`, 200)
	before := api("GET", settings, "", 200)
	for _, invalid := range []string{`{"enabled":true}`, `{"enabled":true,"mode":"allow"}`, `{"enabled":true,"mode":"deny","deny":[]}`, `{"enabled":true,"mode":"allow","allow":["*"]}`, `{"enabled":true,"mode":"all","denny":["a"]}`, `{"enabled":true,"mode":"all"}{}`} {
		api("POST", settings, invalid, 400)
	}
	if api("GET", settings, "", 200) != before {
		t.Fatal("rejected settings affected live policy")
	}

	originCA, err := ca.NewInMemorySelfSignedCA()
	if err != nil {
		t.Fatal(err)
	}
	cert, err := originCA.IssueCert("localhost")
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "ok") }))
	server.TLS = &tls.Config{Certificates: []tls.Certificate{*cert}}
	server.StartTLS()
	defer server.Close()
	if !strings.HasPrefix(server.URL, "https://127.0.0.1:") {
		t.Fatal("expected loopback")
	}
	upstream := x509.NewCertPool()
	upstream.AddCert(originCA.GetCA())
	httpproc.SetUpstreamClient(&http.Client{Transport: &http.Transport{
		TLSClientConfig: &tls.Config{RootCAs: upstream}, DisableKeepAlives: true, DialContext: e.app.Engine.Listener().DialContext,
	}, Timeout: 5 * time.Second})
	defer httpproc.SetUpstreamClient(e.app.Engine.UpstreamClient())
	current := e.app.Engine.CA().GetCA()
	roots := upstream.Clone()
	roots.AddCert(current)
	request := func(trust *x509.CertPool, sni string) (*x509.Certificate, error) {
		c := http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxy), DisableKeepAlives: true, TLSClientConfig: &tls.Config{RootCAs: trust, ServerName: sni}}, Timeout: 7 * time.Second}
		r, err := c.Get(server.URL + "/probe")
		if err != nil {
			return nil, err
		}
		defer r.Body.Close()
		b, err := io.ReadAll(r.Body)
		if err != nil || r.StatusCode != 200 || string(b) != "ok" {
			t.Fatalf("HTTP %d %v", r.StatusCode, err)
		}
		return r.TLS.PeerCertificates[0], nil
	}
	const capture = "/flowlens/capture"
	const all = `{"mode":"all","enabled":true}`
	const start = `{"capture":{"mode":"all"}}`
	api("POST", capture, start, 200)
	for _, tc := range []struct{ name, policy, sni, code string }{
		{"disabled", `{"mode":"all","enabled":false}`, "localhost", "disabled"},
		{"allow-match", `{"mode":"allow","enabled":true,"allow":["*.LOCALHOST"]}`, "localhost", "decrypted"},
		{"allow-miss", `{"mode":"allow","enabled":true,"allow":["other.test"]}`, "localhost", "out_of_scope"},
		{"deny-match", `{"mode":"deny","enabled":true,"deny":["localhost"]}`, "localhost", "out_of_scope"},
		{"deny-miss", `{"mode":"deny","enabled":true,"deny":["other.test"]}`, "localhost", "decrypted"},
		{"no-sni", all, "", "no_sni"},
		{"all", all, "localhost", "decrypted"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			api("POST", settings, tc.policy, 200)
			api("POST", "/flowlens/clear", "{}", 200)
			leaf, err := request(roots, tc.sni)
			if err != nil {
				t.Fatal(err)
			}
			decrypted := tc.code == "decrypted"
			if (leaf.CheckSignatureFrom(current) == nil) != decrypted || bytes.Equal(leaf.Raw, cert.Certificate[0]) == decrypted {
				t.Fatal("unexpected TLS issuer")
			}
			if strings.Contains(api("GET", "/api/sessions", "", 200), "/probe") != decrypted {
				t.Fatal("unexpected HTTP capture")
			}
			result := api("GET", "/flowlens/https/diagnostics", "", 200)
			if !strings.Contains(result, `"code":"`+tc.code+`"`) || strings.Contains(result, "/probe") {
				t.Fatalf("wrong diagnostic %s", result)
			}
		})
	}
	api("POST", settings, all, 200)
	api("POST", capture, `{"capture":{"mode":"off"}}`, 200)
	if !strings.Contains(api("GET", settings, "", 200), `"enabled":true`) {
		t.Fatal("lost independent setting")
	}
	if leaf, err := request(upstream, "localhost"); err != nil || !bytes.Equal(leaf.Raw, cert.Certificate[0]) {
		t.Fatal("decrypted while capture paused")
	}
	api("POST", capture, start, 200)
	const bypass = "/api/tun/decrypt-bypass"
	_, port, _ := net.SplitHostPort(server.Listener.Addr().String())
	host := "localhost:" + port
	for _, target := range []string{bypass + "/" + url.PathEscape(host), bypass} {
		api("POST", "/flowlens/clear", "{}", 200)
		var badCA x509.UnknownAuthorityError
		if _, err := request(upstream, "localhost"); !errors.As(err, &badCA) {
			t.Fatalf("expected client rejection, got %v", err)
		}
		for deadline := time.Now().Add(2 * time.Second); len(e.app.Engine.BypassHosts()) == 0 && time.Now().Before(deadline); {
			time.Sleep(10 * time.Millisecond)
		}
		if !strings.Contains(api("GET", bypass, "", 200), host) || !strings.Contains(api("GET", "/flowlens/https/diagnostics", "", 200), "client_rejected") {
			t.Fatal("no rejection or bypass recorded")
		}
		if leaf, err := request(roots, "localhost"); err != nil || !bytes.Equal(leaf.Raw, cert.Certificate[0]) {
			t.Fatal("expected tunnel")
		}
		if !strings.Contains(api("GET", "/flowlens/https/diagnostics", "", 200), `"code":"bypass"`) {
			t.Fatal("no bypass diagnostic")
		}
		api("DELETE", target, "", 200)
		if leaf, err := request(roots, "localhost"); err != nil || leaf.CheckSignatureFrom(current) != nil {
			t.Fatal("retry did not restore decryption")
		}
	}

	t.Run("android-client-trust", func(t *testing.T) {
		testAndroidClientTrust(t, e, api, server.Listener.Addr().String(), upstream)
	})

	// Use only a synthetic server identity for this local test.
	key, err := x509.MarshalPKCS8PrivateKey(cert.PrivateKey)
	if err != nil {
		t.Fatal(err)
	}
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: cert.Certificate[0]})
	keyPEM := pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: key})
	data, _ := json.Marshal(map[string]string{"certPEM": string(certPEM), "keyPEM": string(keyPEM)})
	const serverCerts = "/api/server-certs"
	api("POST", serverCerts, `{"certPEM":"invalid","keyPEM":"invalid"}`, 400)
	response := api("POST", serverCerts, string(data), 200)
	var env struct{ Data struct{ ID string } }
	if json.Unmarshal([]byte(response), &env) != nil || len(env.Data.ID) != 64 {
		t.Fatal("import failed")
	}
	items := api("GET", serverCerts, "", 200)
	if strings.Contains(items+response, "PRIVATE KEY") || strings.Contains(items+response, "keyPEM") || !strings.Contains(items, env.Data.ID) {
		t.Fatal("unexpected metadata")
	}
	if _, err = os.Stat(filepath.Join(e.home, "certificates", "servercerts.json")); !os.IsNotExist(err) {
		t.Fatal("persisted site key")
	}
	api("POST", "/flowlens/clear", "{}", 200)
	if leaf, err := request(upstream, "localhost"); err != nil || !bytes.Equal(leaf.Raw, cert.Certificate[0]) || !strings.Contains(api("GET", "/api/sessions", "", 200), "/probe") {
		t.Fatal("custom site identity was not used")
	}
	api("DELETE", serverCerts+"?id="+env.Data.ID, "", 200)
	if leaf, err := request(roots, "localhost"); err != nil || leaf.CheckSignatureFrom(current) != nil {
		t.Fatal("did not return to dynamic certificates")
	}
}
