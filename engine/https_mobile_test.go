//go:build android || (linux && ohos)

package engine

import (
	"crypto/tls"
	"crypto/x509"
	"io"
	"net/http"
	"net/http/httptest"
	"runtime"
	"strings"
	"testing"
	"time"

	C "github.com/metacubex/mihomo/constant"
	"github.com/mintfog/sniffy/ca"
	httpproc "github.com/mintfog/sniffy/capture/processors/http"
)

// Exercises the mobile TUN capture path without attaching a VPN device.
// The test uses a temporary home, in-memory certificates and loopback only.
func TestMobileDefaultsAndTrust(t *testing.T) {
	e, err := New(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer e.Close()
	opts := e.tunOptions()
	if opts.Stack != C.TunGvisor || opts.MTU != 1500 || e.tunPrefs.DNSHijack || e.tunActive() {
		t.Fatal("unexpected TUN defaults", e.tunPrefs)
	}
	if e.capture.Load().Mode != "off" || e.https.Enabled || e.https.Mode != "allow" {
		t.Fatal("unexpected capture defaults")
	}
	status, err := e.caStatus()
	if err != nil || status.(caReport).Android != (runtime.GOOS == "android") || len(status.(caReport).DER) == 0 {
		t.Fatal("platform CA status incorrect")
	}

	origin, err := ca.NewInMemorySelfSignedCA()
	if err != nil {
		t.Fatal(err)
	}
	cert, err := origin.IssueCert("localhost")
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "ok") }))
	server.TLS = &tls.Config{Certificates: []tls.Certificate{*cert}}
	server.StartTLS()
	defer server.Close()
	up := x509.NewCertPool()
	up.AddCert(origin.GetCA())
	httpproc.SetUpstreamClient(&http.Client{Transport: &http.Transport{
		TLSClientConfig: &tls.Config{RootCAs: up}, DisableKeepAlives: true,
		DialContext: e.app.Engine.Listener().DialContext,
	}, Timeout: 5 * time.Second})
	defer httpproc.SetUpstreamClient(e.app.Engine.UpstreamClient())
	call := func(method, path, body string, want int) string {
		w := httptest.NewRecorder()
		r := httptest.NewRequest(method, path, strings.NewReader(body))
		r.Header.Set("Authorization", "Bearer "+e.token)
		e.dispatch(w, r, false)
		if w.Code != want {
			t.Fatalf("API code %d", w.Code)
		}
		return w.Body.String()
	}
	testAndroidClientTrust(t, e, call, server.Listener.Addr().String(), up)
}
