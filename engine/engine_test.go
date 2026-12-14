//go:build windows

package engine

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestNetwork(t *testing.T) {
	e, err := New(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer e.Close()
	t.Run("profile-trial", func(t *testing.T) { testProfileTrialLifecycle(t, e) })
	var requests atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"success":true}`)
	}))
	defer server.Close()
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "CONNECT" {
			t.Errorf("expected CONNECT got %s", r.Method)
		}
		c, _, err := w.(http.Hijacker).Hijack()
		if err != nil {
			return
		}
		defer c.Close()
		io.WriteString(c, "HTTP/1.1 200 Connection established\r\n\r\n")
		buf := make([]byte, 4096)
		c.SetDeadline(time.Now().Add(4 * time.Second))
		c.Read(buf)
		io.WriteString(c, "HTTP/1.1 200 OK\r\nContent-Length: 6\r\nConnection: close\r\n\r\nrouted")
	}))
	defer proxy.Close()
	p := strings.Split(proxy.URL, ":")
	yaml := `proxies:
  - {name: LOCAL, type: http, server: 127.0.0.1, port: ` + p[len(p)-1] + `}
proxy-groups:
  - {name: SELECT, type: select, proxies: [LOCAL, DIRECT]}
rules:
  - DOMAIN,blocked.test,REJECT
  - DOMAIN,route.test,SELECT
  - MATCH,DIRECT
`
	if err = e.apply(Profile{YAML: yaml}, true); err != nil {
		t.Fatal(err)
	}
	if err = e.start(0, false); err != nil {
		t.Fatal(err)
	}
	pu, _ := url.Parse("http://127.0.0.1:" + strconv.Itoa(int(e.proxyPort.Load())))
	tr := &http.Transport{Proxy: http.ProxyURL(pu), DisableKeepAlives: true}
	defer tr.CloseIdleConnections()
	cli := http.Client{Transport: tr, Timeout: 6 * time.Second}
	call := func(target string) string {
		r, err := cli.Get(target)
		if err != nil {
			return "ERROR " + err.Error()
		}
		defer r.Body.Close()
		b, _ := io.ReadAll(r.Body)
		return string(b)
	}
	t.Run("concurrent-inbounds", func(t *testing.T) { testConcurrentInbounds(t, e, call) })
	for _, mode := range []string{"off", "all", "scope"} {
		if err = e.setCapture(Capture{Mode: mode, Hosts: []string{"route.test"}}); err != nil {
			t.Fatal(err)
		}
		if v := call(server.URL + "/first"); !strings.Contains(v, "true") {
			t.Errorf("%s direct got %q", mode, v)
		}
		if v := call("http://route.test/hello"); v != "routed" {
			t.Errorf("%s proxy got %q", mode, v)
		}
		if v := call("http://blocked.test/"); strings.Contains(v, "routed") || strings.Contains(v, "true") {
			t.Errorf("%s reject got %q", mode, v)
		}
		sessions, n := e.app.Service.Sessions(1, 15)
		t.Logf("%s: %d sessions, %+v", mode, n, e.history.list(4))
		expected := map[string]int{"off": 0, "all": 2, "scope": 3}[mode]
		if n != expected {
			t.Errorf("wanted %d flows, got %d", expected, n)
		}
		if n > 0 {
			row := sessions[0]
			hit := false
			for _, item := range e.history.list(15) {
				if item.Flow == row.ID && len(item.Chain) > 0 {
					hit = true
				}
			}
			if !hit {
				t.Error("flow without a corresponding route", row.ID)
			}
		}
	}
	if requests.Load() != 3 {
		t.Fatal("unexpected request count", requests.Load())
	}
	e.setCapture(Capture{Mode: "off"})
	apiCall := func(method, path, body string, want int) string {
		req, _ := http.NewRequest(method, "http://"+e.addr+path, strings.NewReader(body))
		if want != 401 {
			req.Header.Set("Authorization", "Bearer "+e.token)
		}
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		b, _ := io.ReadAll(res.Body)
		if res.StatusCode != want {
			t.Errorf("%s: %d: %s", path, res.StatusCode, string(b))
		}
		return string(b)
	}
	t.Run("route-and-timing", func(t *testing.T) { testCapturedRoute(t, e, apiCall) })
	t.Run("change-feed", func(t *testing.T) { testChangeFeed(t, e) })
	apiCall("GET", "/api/sessions", "", 401)
	apiCall("GET", "/api/certificate/export", "", 403)
	apiCall("GET", "/api/sessions", "", 200)
	apiCall("POST", "/flowlens/profile", `{"profile":{"yaml":"not a profile"}}`, 400)
	if e.profile.YAML != yaml {
		t.Fatal("failed import replaced active profile")
	}
	r := apiCall("POST", "/api/compose", `{"method":"GET","url":"http://route.test/again"}`, 200)
	var result struct{ Data struct{ FlowID string } }
	json.Unmarshal([]byte(r), &result)
	deadline := time.Now().Add(4 * time.Second)
	for {
		ss, found := e.app.Service.Session(result.Data.FlowID)
		if found && ss.Response != nil && ss.Response.Status == 200 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("replay failed: %s %+v", r, ss)
		}
		time.Sleep(15 * time.Millisecond)
	}

	t.Run("tools", func(t *testing.T) { testTools(t, e, apiCall, call, server.URL, pu) })
	t.Run("pairing", func(t *testing.T) { testPairing(t, e) })
	t.Run("MCP", func(t *testing.T) { testMCP(t, e, apiCall) })
	t.Run("TLS-origin", func(t *testing.T) { testOriginDiagnostic(t, e, pu) })
	t.Run("HTTPS-controls", func(t *testing.T) { testHTTPSControls(t, e, apiCall, pu) })
	t.Run("transparent-target", func(t *testing.T) { testTransparentTarget(t, e) })
	t.Run("captured-flow-sessions", func(t *testing.T) { testCapturedFlowSessions(t, e, apiCall) })
	t.Run("quick-config", func(t *testing.T) { testQuickConfig(t, e) })
	t.Run("library", func(t *testing.T) { testLibrarySwitch(t, e) })
	t.Run("capture-workspace", func(t *testing.T) { testCaptureWorkspace(t, e) })
	t.Run("application-capture", func(t *testing.T) { testAppCaptureScope(t, e) })
	t.Run("offline-profile-and-preferences", func(t *testing.T) { testPreferences(t, e, apiCall) })
}
