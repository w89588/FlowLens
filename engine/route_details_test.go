//go:build windows

package engine

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptrace"
	"net/netip"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/component/dialer"
)

func testCapturedRoute(t *testing.T, e *Engine, call func(string, string, string, int) string) {
	before := len(e.history.list(3000))
	conn, err := e.maintenanceDial(context.Background(), "tcp", "blocked.test:443")
	if err == nil || conn != nil || len(e.history.list(3000)) != before {
		t.Error("maintenance caller ignored reject or wrote capture history")
	}
	var row Route
	for _, r := range e.history.list(50) {
		if r.Host == "route.test" && r.Flow != "" {
			row = r
			break
		}
	}
	if row.Policy != "SELECT" || len(row.Chain) != 2 || row.Chain[0] != "LOCAL" {
		t.Fatalf("missing policy path %+v", row)
	}
	data := call("GET", "/flowlens/timing?flow="+row.Flow, "", 200)
	var timing struct{ Data map[string]any }
	if json.Unmarshal([]byte(data), &timing) != nil {
		t.Fatal("invalid timing response")
	}
	for _, stage := range []string{"tcp", "ttfb", "download"} {
		if _, ok := timing.Data[stage].(float64); !ok {
			t.Errorf("no %s measurement for local HTTP request: %s", stage, data)
		}
	}
	if timing.Data["tls"] != nil || timing.Data["ips"] != nil {
		t.Error("TCP peer mistaken for HTTP target")
	}
	call("GET", "/flowlens/timing?flow="+row.Flow, "", 401)
	var cfg struct {
		Data struct {
			Revision string
			Rules    []string
		}
	}
	if json.Unmarshal([]byte(call("GET", "/flowlens/config", "", 200)), &cfg) != nil {
		t.Fatal("config")
	}
	sample := routeSample{ID: row.ID, Flow: row.Flow}
	preview := func(rule string, code int) string {
		request := editorRequest{Sample: &sample, Revision: cfg.Data.Revision, CheckOnly: true, Changes: map[string]any{"rules": append([]string{rule}, cfg.Data.Rules...)}}
		b, _ := json.Marshal(request)
		return call("POST", "/flowlens/config", string(b), code)
	}
	if !strings.Contains(preview("DOMAIN,route.test,DIRECT", 200), `"result":"DIRECT"`) {
		t.Fatal("domain simulation")
	}
	if row.Process != "" && !strings.Contains(preview("PROCESS-NAME,"+row.Process+",SELECT", 200), `"result":"SELECT"`) {
		t.Fatal("process simulation")
	}
	preview("DOMAIN,elsewhere.test,DIRECT", 400)
	sample.ID = 123456789
	preview("DOMAIN,route.test,DIRECT", 400)
	if !strings.Contains(call("GET", "/flowlens/config", "", 200), cfg.Data.Revision) {
		t.Fatal("preview changed revision")
	}
}

func testChangeFeed(t *testing.T, e *Engine) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, "GET", "http://"+e.addr+"/flowlens/changes", nil)
	req.Header.Set("Authorization", "Bearer "+e.token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	d := json.NewDecoder(resp.Body)
	var event change
	if err = d.Decode(&event); err != nil || event.Kind != "ready" {
		t.Fatalf("ready: %v %+v", err, event)
	}
	e.history.add(Route{ID: e.history.next.Add(1), Target: "feed.test:443"})
	for {
		var m struct {
			Kind string
			Row  Route
		}
		if err = d.Decode(&m); err != nil {
			t.Fatalf("streaming route failed: %v", err)
		}
		if m.Kind == "route" && m.Row.Target == "feed.test:443" {
			break
		}
	}
}

func TestChangeFeedOverflow(t *testing.T) {
	var h changeHub
	c, done := h.subscribe()
	for i := 0; i < 200; i++ {
		h.publish(change{Kind: "http", Row: i})
	}
	found := false
	for len(c) > 0 {
		if (<-c).(change).Kind == "reset" {
			found = true
		}
	}
	done()
	if !found || len(h.clients) > 0 {
		t.Fatal("overflow must trigger resync")
	}
}

func TestClockStagesAndRetention(t *testing.T) {
	var h requestTimings
	ctx := lookupTrace(h.trace(context.Background(), "req"), "local.test")
	dialer.ReportFlowLensLookup(ctx, "proxy.test", []netip.Addr{netip.MustParseAddr("127.0.0.1")}, time.Now(), nil)
	if h.snapshot("req")["ips"] != nil {
		t.Fatal("wrong DNS result")
	}
	dialer.ReportFlowLensLookup(ctx, "local.test", []netip.Addr{netip.MustParseAddr("192.0.2.5")}, time.Now(), nil)
	tr := httptrace.ContextClientTrace(ctx)
	tr.TLSHandshakeStart()
	tr.TLSHandshakeDone(tls.ConnectionState{Version: tls.VersionTLS13}, nil)
	tr.WroteRequest(httptrace.WroteRequestInfo{})
	tr.GotFirstResponseByte()
	body := traceBody(ctx, io.NopCloser(strings.NewReader("secretResponse")))
	io.ReadAll(body)
	body.Close()
	got := h.snapshot("req")
	b, _ := json.Marshal(got)
	if got["tlsVersion"] != "TLS 1.3" || got["dns"] == nil || got["ttfb"] == nil || got["download"] == nil || !strings.Contains(string(b), "192.0.2.5") || strings.Contains(string(b), "secretResponse") {
		t.Fatalf("invalid timing: %s", b)
	}
	for i := range 1501 {
		h.trace(context.Background(), strconv.Itoa(i))
	}
	if len(h.byID) != 1500 || len(h.snapshot("req")) > 0 {
		t.Fatal("unbounded timing cache")
	}
	h.clear()
	if len(h.byID) != 0 {
		t.Fatal("clock cache not cleared")
	}
}

func TestTUNAddressPlan(t *testing.T) {
	p := defaultTunPrefs()
	p.Exclude = []string{"10.1.2.3/8", "10.0.0.0/8", "fd12::1/48"}
	if err := p.normalize(); err != nil || len(p.Exclude) != 2 || p.Exclude[0] != "10.0.0.0/8" {
		t.Fatal("canonical route prefixes", err)
	}
	routes, err := p.routes()
	if err != nil {
		t.Fatal(err)
	}
	for addr, want := range map[string]bool{"10.0.1.2": false, "fd12::ab": false, "192.0.2.5": true, "2001:db8::1": true} {
		found := false
		for _, p := range routes {
			if netip.MustParsePrefix(p).Contains(netip.MustParseAddr(addr)) {
				found = true
			}
		}
		if found != want {
			t.Errorf("unexpected route %s", addr)
		}
	}
	for _, v := range []string{"0.0.0.0/0", "::/0", "invalid", "10.1.1.1/42", "::ffff:127.0.0.1/128"} {
		p.Exclude = []string{v}
		if p.normalize() == nil {
			t.Fatalf("invalid route accepted %s", v)
		}
	}
	p.Exclude = nil
	p.Stack = "bad"
	if p.normalize() == nil {
		t.Fatal("accepted stack")
	}
	p.Stack = "mixed"
	p.MTU = 1000
	if p.normalize() == nil {
		t.Fatal("accepted MTU")
	}
}
