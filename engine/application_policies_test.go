//go:build windows

package engine

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"slices"
	"testing"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
)

func appRow(name, target string, capture bool) map[string]any {
	return map[string]any{"process": name, "target": target, "capture": capture}
}

func TestApplicationPolicies(t *testing.T) {
	defer config.SetProxyNameList(config.GetProxyNameList())
	for _, bad := range []any{
		[]any{appRow("", "DIRECT", true)}, []any{appRow("*.exe", "DIRECT", false)},
		[]any{appRow("X", "", false)}, []any{appRow("x", "A", false), appRow("X", "B", true)},
		[]any{appRow("UID 123", "DIRECT", true)}, []any{appRow("app,REJECT", "DIRECT", true)},
		[]any{appRow("app", "DIRECT\nMATCH,REJECT", true)}, []any{appRow("a", "DIRECT", true), map[string]any{"process": "x"}},
	} {
		if _, err := applicationPolicies(bad); err == nil {
			t.Fatal("accepted invalid policy")
		}
	}
	p := Profile{YAML: editorFixture, URL: "https://unit.invalid", Follow: true, Overrides: map[string]any{
		appPolicies: []any{appRow("test.exe", "REJECT", true), appRow("org.demo", "S2", false), appRow("observe.exe", "", true)},
	}}
	e := &Engine{profile: p, library: newLibrary()}
	raw, err := rawProfile(p)
	if err != nil {
		t.Fatal(err)
	}
	rules := slices.Clone(raw.Rule)
	view, _ := e.profileView(p, raw)
	if !slices.Equal(view["captureApps"].([]string), []string{"observe.exe", "test.exe"}) || !slices.Equal(view["rules"].([]string), rules) {
		t.Fatal("rule text contaminated")
	}
	cfg, err := compileProfile(p)
	if err != nil {
		t.Fatal(err)
	}
	if len(cfg.Rules) != len(rules)+2 {
		t.Fatal("application layer size")
	}
	for _, test := range []struct{ app, expected string }{{"TEST.exe", "REJECT"}, {"observe.exe", "S1"}, {"org.demo", "S2"}, {"other", "S1"}} {
		sample := routeSample{Trace: true, Host: "local.test", Process: test.app, IP: "127.0.0.1"}
		result, err := e.simulate(cfg, sample, raw, raw)
		if err != nil || result["result"] != test.expected {
			t.Fatalf("%s: %v %v", test.app, result, err)
		}
	}
	if err := p.updateSubscription(downloadedProfile{YAML: DefaultProfile}); err != nil {
		t.Fatal(err)
	}
	if _, err := compileProfile(p); err == nil {
		t.Fatal("removed group was ignored")
	}
	if e.profile.YAML != editorFixture {
		t.Fatal("previous subscription modified")
	}
	bad := editorRequest{Revision: str(view["revision"]), Changes: map[string]any{appPolicies: []any{appRow("bad.exe", "Absent", false)}}, CheckOnly: true}
	b, _ := json.Marshal(bad)
	rr := httptest.NewRecorder()
	e.configEditor(rr, httptest.NewRequest("POST", "/flowlens/config", bytes.NewReader(b)))
	if rr.Code != 400 || !bytes.Contains(rr.Body.Bytes(), []byte("应用分流")) {
		t.Fatal("unresolved group")
	}
}

func testAppCaptureScope(t *testing.T, e *Engine) {
	if err := e.setCapture(Capture{Mode: "off"}); err != nil {
		t.Fatal(err)
	}
	p := Profile{YAML: DefaultProfile, Overrides: map[string]any{appPolicies: []any{appRow("app.exe", "DIRECT", true), appRow("another.exe", "DIRECT", false)}}}
	if err := e.apply(p, true); err != nil {
		t.Fatal(err)
	}
	if e.capture.Load().Mode != "off" {
		t.Fatal("app rules started capture")
	}
	c := Capture{Mode: "scope", Apps: []string{"another.exe"}, ProfileID: e.library.Active}
	if e.setCapture(c) == nil {
		t.Fatal("stale approval accepted")
	}
	c.Apps = []string{"app.exe"}
	if err := e.setCapture(c); err != nil {
		t.Fatal(err)
	}
	if !e.capture.Load().matches(&C.Metadata{Process: "APP.EXE"}) || e.capture.Load().matches(&C.Metadata{Process: "other.exe"}) || e.capture.Load().matches(&C.Metadata{}) {
		t.Fatal("unexpected capture scope")
	}
	p.Overrides = map[string]any{appPolicies: []any{appRow("other.exe", "DIRECT", true)}}
	if err := e.apply(p, true); err != nil || e.capture.Load().Mode != "off" {
		t.Fatal("scope changed without consent", err)
	}
	c.Apps = []string{"other.exe"}
	if err := e.setCapture(c); err != nil {
		t.Fatal(err)
	}
	testLibCall(t, e, libraryRequest{Action: "clone", Name: "名单副本", ID: e.library.Active}, false, nil)
	testLibCall(t, e, libraryRequest{Action: "switch", ID: e.library.Entries[len(e.library.Entries)-1].ID}, false, nil)
	if e.capture.Load().Mode != "off" || e.setCapture(c) == nil {
		t.Fatal("approval survived profile switch")
	}
}
