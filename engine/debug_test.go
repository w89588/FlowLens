//go:build windows

package engine

import (
	"bytes"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"github.com/gorilla/websocket"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"
)

type apiFunc func(string, string, string, int) string

func testTools(t *testing.T, e *Engine, api apiFunc, call func(string) string, base string, proxy *url.URL) {
	if err := e.setCapture(Capture{Mode: "all"}); err != nil {
		t.Fatal(err)
	}
	defer e.setCapture(Capture{Mode: "off"})
	if !strings.Contains(api("GET", "/api/certificate/ca", "", 200), "BEGIN CERTIFICATE") {
		t.Fatal("missing public certificate")
	}
	for _, path := range []string{"/api/plugins", "/api/sessions", "/api/intercept/rules", "/api/breakpoints", "/api/breakpoints/rules", "/api/stream-sessions", "/api/websocket-sessions"} {
		var env struct{ Data []map[string]any }
		if err := json.Unmarshal([]byte(api("GET", path, "", 200)), &env); err != nil {
			t.Errorf("%s: %v", path, err)
		}
	}
	t.Run("SOCKS5-UDP", func(t *testing.T) {
		host := net.IPv4(127, 0, 0, 1)
		server, err := net.ListenUDP("udp4", &net.UDPAddr{IP: host})
		if err != nil {
			t.Fatal(err)
		}
		defer server.Close()
		go func() {
			b := make([]byte, 500)
			n, a, err := server.ReadFromUDP(b)
			if err == nil {
				server.WriteToUDP(b[:n], a)
			}
		}()
		c, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: host, Port: int(e.proxyPort.Load())})
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		c.SetDeadline(time.Now().Add(4 * time.Second))
		packet := binary.BigEndian.AppendUint16([]byte{0, 0, 0, 1, 127, 0, 0, 1}, uint16(server.LocalAddr().(*net.UDPAddr).Port))
		packet = append(packet, []byte("flowlens-udp")...)
		if _, err = c.Write(packet); err != nil {
			t.Fatal(err)
		}
		b := make([]byte, 500)
		n, err := c.Read(b)
		if err != nil || !bytes.Equal(b[:n], packet) {
			t.Errorf("SOCKS5 UDP mismatch %v", err)
		}
		if !strings.Contains(strings.ToLower(api("GET", "/flowlens/history", "", 200)), `"protocol":"udp"`) {
			t.Error("UDP rule trace missing")
		}
	})
	t.Run("JavaScript", func(t *testing.T) {
		api("POST", "/api/plugins", `{"manifest":{"id":"flowlens-test","name":"Test script","version":"1.0.0","enabled":false},"source":"function onResponse(f){if(f.url.indexOf('/script')>=0){ f.response.body='script-applied'; }}"}`, 200)
		api("POST", "/api/plugins/flowlens-test/enable", "{}", 200)
		defer api("DELETE", "/api/plugins/flowlens-test", "", 200)
		if v := call(base + "/script"); v != "script-applied" {
			t.Errorf("JS result %s", v)
		}
	})
	t.Run("Mock", func(t *testing.T) {
		api("POST", "/api/intercept/rules", `{"name":"demo","enabled":true,"logicOperator":"AND","conditions":[{"type":"url_path","operator":"contains","value":"/mock"}],"actions":[{"type":"auto_respond","parameters":{"response":{"status":201,"body":"local mock","contentType":"text/plain"}}}]}`, 200)
		if v := call(base + "/mock"); v != "local mock" {
			t.Errorf("mock %q", v)
		}
	})
	t.Run("Breakpoint", func(t *testing.T) {
		api("POST", "/api/breakpoints/rules", `{"url":"/pause","onRequest":true,"enabled":true}`, 200)
		ch := make(chan string, 1)
		go func() { ch <- call(base + "/pause") }()
		deadline := time.Now().Add(3 * time.Second)
		for {
			var env struct{ Data []struct{ ID string } }
			json.Unmarshal([]byte(api("GET", "/api/breakpoints", "", 200)), &env)
			if len(env.Data) > 0 {
				api("POST", "/api/breakpoints/"+env.Data[0].ID+"/resume", "{}", 200)
				break
			}
			if time.Now().After(deadline) {
				t.Fatal("did not pause")
			}
			time.Sleep(25 * time.Millisecond)
		}
		if v := <-ch; !strings.Contains(v, "true") {
			t.Errorf("resume %q", v)
		}
	})
	t.Run("HAR", func(t *testing.T) {
		call(base + "/credentials?token=private-test-123")
		archive := api("POST", "/api/export", `{"format":"har","includeResponseBody":true,"includeRequestBody":true,"sanitize":{"redact":true,"omitClientInfo":true}}`, 200)
		if !json.Valid([]byte(archive)) || !strings.Contains(archive, "credentials") || strings.Contains(archive, "private-test-123") {
			t.Errorf("bad or unredacted archive")
		}
		result := api("POST", "/api/import", archive, 200)
		var env struct{ Data struct{ Imported int } }
		if json.Unmarshal([]byte(result), &env) != nil || env.Data.Imported == 0 {
			t.Error("HAR import failed")
		}

	})
	t.Run("TLS-pass-through", func(t *testing.T) {
		ts := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "tls-ok") }))
		defer ts.Close()
		roots := x509.NewCertPool()
		roots.AddCert(ts.Certificate())
		tr := &http.Transport{Proxy: http.ProxyURL(proxy), TLSClientConfig: &tls.Config{RootCAs: roots}}
		defer tr.CloseIdleConnections()
		c := http.Client{Transport: tr, Timeout: 4 * time.Second}
		res, err := c.Get(ts.URL + "/private-path")
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		data, _ := io.ReadAll(res.Body)
		if string(data) != "tls-ok" || !res.TLS.PeerCertificates[0].Equal(ts.Certificate()) {
			t.Error("TLS altered")
		}
		if strings.Contains(api("GET", "/api/sessions", "", 200), "private-path") {
			t.Error("unexpected TLS contents")
		}
	})
	t.Run("opt-in-HTTP2", func(t *testing.T) {
		ts := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path == "/hello.Echo/Reply" {
				if r.ProtoMajor != 2 {
					t.Errorf("expected gRPC over h2, got %s", r.Proto)
				}
				w.Header().Set("Content-Type", "application/grpc")
				w.Header().Set("Trailer", "Grpc-Status")
				b, _ := io.ReadAll(r.Body)
				w.Write(b)
				w.Header().Set("Grpc-Status", "0")
				return
			}
			w.Header().Set("Content-Type", "application/json")
			io.WriteString(w, `{"source":"test-http2"}`)
		}))
		ts.EnableHTTP2 = true
		ts.StartTLS()
		defer ts.Close()
		// Trust this transient loopback fixture for the duration of the test only.
		if err := e.app.Engine.SetTLSInsecureHosts([]string{"localhost", "127.0.0.1"}); err != nil {
			t.Fatal(err)
		}
		defer e.app.Engine.SetTLSInsecureHosts(nil)
		if err := e.setCapture(Capture{Mode: "all", Decrypt: []string{"localhost"}}); err != nil {
			t.Fatal(err)
		}
		defer e.setCapture(Capture{Mode: "all"})
		roots := x509.NewCertPool()
		if !roots.AppendCertsFromPEM(e.app.Service.CertificatePEM()) {
			t.Fatal("invalid CA")
		}
		tr := &http.Transport{Proxy: http.ProxyURL(proxy), ForceAttemptHTTP2: true, TLSClientConfig: &tls.Config{RootCAs: roots, ServerName: "localhost"}}
		defer tr.CloseIdleConnections()
		c := http.Client{Transport: tr, Timeout: 6 * time.Second}
		res, err := c.Get(strings.Replace(ts.URL, "127.0.0.1", "localhost", 1) + "/authorized-http2")
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		data, _ := io.ReadAll(res.Body)
		if res.ProtoMajor != 2 || !strings.Contains(string(data), "test-http2") {
			t.Errorf("%s response %s", res.Proto, string(data))
		}
		if !strings.Contains(api("GET", "/api/sessions", "", 200), "authorized-http2") {
			t.Error("missing authorized HTTP/2 session")
		}
		t.Run("gRPC", func(t *testing.T) {
			frame := []byte{0, 0, 0, 0, 4, 10, 2, 104, 105}
			req, _ := http.NewRequest("POST", strings.Replace(ts.URL, "127.0.0.1", "localhost", 1)+"/hello.Echo/Reply", bytes.NewReader(frame))
			req.Header.Set("Content-Type", "application/grpc")
			req.Header.Set("TE", "trailers")
			res, err := c.Do(req)
			if err != nil {
				t.Fatal(err)
			}
			defer res.Body.Close()
			b, err := io.ReadAll(res.Body)
			if err != nil || !bytes.Equal(frame, b) || res.Trailer.Get("Grpc-Status") != "0" {
				t.Errorf("grpc response %d %v %v %q", res.StatusCode, res.Trailer, err, b)
			}
			if !strings.Contains(api("GET", "/api/stream-sessions", "", 200), "/hello.Echo/Reply") {
				t.Error("missing gRPC session")
			}
		})

	})
	t.Run("SSE", func(t *testing.T) {
		s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "text/event-stream")
			fmt.Fprintf(w, "data: stream-test\n\n")
			w.(http.Flusher).Flush()
		}))
		defer s.Close()
		if v := call(s.URL + "/events"); !strings.Contains(v, "stream-test") {
			t.Fatalf("SSE %s", v)
		}
		if !strings.Contains(api("GET", "/api/stream-sessions", "", 200), "/events") {
			t.Error("missing SSE session")
		}
	})
	t.Run("WebSocket", func(t *testing.T) {
		s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			up := websocket.Upgrader{}
			c, err := up.Upgrade(w, r, nil)
			if err != nil {
				return
			}
			defer c.Close()
			if typ, b, err := c.ReadMessage(); err == nil {
				c.WriteMessage(typ, b)
			}
		}))
		defer s.Close()
		d := websocket.Dialer{Proxy: http.ProxyURL(proxy), HandshakeTimeout: 5 * time.Second}
		ws, _, err := d.Dial("ws"+strings.TrimPrefix(s.URL, "http")+"/socket", nil)
		if err != nil {
			t.Fatal(err)
		}
		defer ws.Close()
		ws.SetReadDeadline(time.Now().Add(4 * time.Second))
		ws.WriteMessage(websocket.TextMessage, []byte("echo"))
		_, msg, err := ws.ReadMessage()
		if err != nil || string(msg) != "echo" {
			t.Fatal(err, string(msg))
		}
		if !strings.Contains(api("GET", "/api/websocket-sessions", "", 200), "/socket") {
			t.Error("missing WebSocket")
		}
	})
}
func testPairing(t *testing.T, e *Engine) {
	info, err := e.pair(true, false, "", false)
	if err != nil {
		t.Fatal(err)
	}
	defer e.closePairing()
	v := info.(map[string]string)
	tr := &http.Transport{TLSClientConfig: &tls.Config{MinVersion: tls.VersionTLS13, InsecureSkipVerify: true, VerifyConnection: func(s tls.ConnectionState) error {
		h := sha256.Sum256(s.PeerCertificates[0].Raw)
		if hex.EncodeToString(h[:]) != v["sha256"] {
			return fmt.Errorf("pair certificate mismatch")
		}
		return nil
	}}}
	defer tr.CloseIdleConnections()
	c := http.Client{Transport: tr, Timeout: 4 * time.Second}
	check := func(method, path, pin string, want int) {
		r, _ := http.NewRequest(method, v["base"]+path, nil)
		if pin != "" {
			if pin == "legacy" {
				r.Header.Set("X-Procs-Pin", strings.Split(v["code"], "-")[1])
			} else {
				r.Header.Set("X-FlowLens-Pin", pin)
			}
		} else {
			r.Header.Set("Authorization", "Bearer "+v["token"])
		}
		res, err := c.Do(r)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		if res.StatusCode != want {
			t.Errorf("pairing %s got %d", path, res.StatusCode)
		}
	}
	pin := strings.Split(v["code"], "-")[1]
	check("POST", "/usb", "invalid", 403)
	check("POST", "/usb", "legacy", 200)
	check("POST", "/usb", pin, 403)
	if v["api"] != "flowlens" {
		t.Fatal("missing pairing protocol version")
	}
	check("GET", "/flowlens/status", "", 200)
	check("GET", "/procs/status", "", 200)
	check("GET", "/procs/profile", "", 403)
	check("POST", "/procs/system", "", 403)
	check("GET", "/flowlens/pair-addresses", "", 403)
	check("GET", "/api/sessions", "", 200)
	check("POST", "/api/sessions/clear", "", 403)
	check("POST", "/flowlens/system", "", 403)
	check("GET", "/flowlens/mcp", "", 403)
	check("POST", "/flowlens/mcp", "", 403)
	check("GET", "/api/certificate/ca", "", 403)
	check("GET", "/flowlens/profile", "", 403)
	check("GET", "/api/plugins", "", 403)
}
func testMCP(t *testing.T, e *Engine, api apiFunc) {
	const path = "/flowlens/mcp"
	config := func(method, body string) map[string]any {
		t.Helper()
		var reply struct{ Data map[string]any }
		if err := json.Unmarshal([]byte(api(method, path, body, 200)), &reply); err != nil {
			t.Fatal(err)
		}
		return reply.Data
	}
	key := token()
	check := func(want int) string {
		r, _ := http.NewRequest("POST", "http://"+e.addr+"/mcp", strings.NewReader(`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"flowlens-test","version":"0.1"}}}`))
		r.Header.Set("Authorization", "Bearer "+key)
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("Accept", "application/json, text/event-stream")
		res, err := (&http.Client{Timeout: 4 * time.Second}).Do(r)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		b, _ := io.ReadAll(res.Body)
		if res.StatusCode != want {
			t.Fatalf("MCP %d %s", res.StatusCode, b)
		}
		return string(b)
	}
	check(403)
	api("GET", path, "", 401)
	if c := config("GET", ""); c["enabled"] != false || len(c) != 1 {
		t.Fatal("disabled MCP exposed connection details")
	}
	const enable = `{"enabled":true}`
	active := config("POST", enable)
	key, _ = active["token"].(string)
	if active["enabled"] != true || active["url"] != "http://"+e.addr+"/mcp" || len(key) != 64 || key == e.token {
		t.Fatal("invalid MCP connection details")
	}
	if config("GET", "")["token"] != key || config("POST", enable)["token"] != key {
		t.Fatal("reading settings or enabling again rotated the MCP token")
	}
	if strings.Contains(api("GET", "/flowlens/status", "", 200), key) || strings.Contains(api("GET", "/flowlens/report", "", 200), key) {
		t.Fatal("MCP credential leaked outside settings")
	}
	r := httptest.NewRequest("GET", "http://"+e.addr+path, nil)
	r.Header.Set("Authorization", "Bearer "+key)
	w := httptest.NewRecorder()
	e.serve(w, r)
	if w.Code != 401 {
		t.Fatal("MCP token granted management access")
	}
	r.Header.Set("Authorization", "Bearer "+e.token)
	w = httptest.NewRecorder()
	e.serve(w, r)
	if w.Code != 200 || w.Header().Get("Cache-Control") != "no-store" || !strings.Contains(w.Body.String(), key) {
		t.Fatal("expected non-cacheable local MCP settings")
	}
	if !strings.Contains(check(200), "serverInfo") {
		t.Error("no MCP server info")
	}
	testMCPPermissions(t, e, api, active)
	const disable = `{"enabled":false}`
	config("POST", disable)
	if c := config("GET", ""); c["enabled"] != false || len(c) != 1 {
		t.Fatal("disabled MCP kept credentials")
	}
	check(403)
	if restarted := config("POST", enable); restarted["token"] == key || len(restarted["permissions"].([]any)) != 0 {
		t.Fatal("reused a revoked MCP token")
	}
	check(403)
	config("POST", disable)
}
