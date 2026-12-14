//go:build windows

package engine

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestFollowSubscription(t *testing.T) {
	before := `dns:
  nameserver-policy:
    a.test: 1.1.1.1
    b.test: 8.8.8.8
proxy-groups:
  - {name: Main, type: select, proxies: [DIRECT, REJECT]}
  - {name: Gone, type: select, proxies: [DIRECT]}
rules:
  - DOMAIN,gone.test,Main
  - DOMAIN,removed.test,DIRECT
  - DOMAIN,changed.test,DIRECT
  - MATCH,Main
`
	after := `dns:
  nameserver-policy:
    a.test: 8.8.4.4
    b.test: 1.1.1.1
    c.test: 9.9.9.9
proxy-groups:
  - {name: Main, type: select, proxies: [Extra, DIRECT]}
  - {name: Extra, type: select, proxies: [DIRECT]}
rules:
  - DOMAIN,new.test,Main
  - DOMAIN,removed.test,DIRECT
  - DOMAIN,changed.test,Main
  - MATCH,DIRECT
`
	p := Profile{URL: "https://example.invalid", YAML: before, Follow: true, Overrides: map[string]any{
		"proxy-groups": []any{
			map[string]any{"name": "Renamed", "originalName": "Main", "proxies": []string{"Local", "DIRECT", "REJECT"}},
			map[string]any{"name": "Gone", "originalName": "Gone"},
			map[string]any{"name": "Local", "originalName": "", "type": "select", "proxies": []string{"DIRECT"}},
		},
		"rules": []string{"DOMAIN,first.test,Local", "DOMAIN,gone.test,Renamed", "DOMAIN,changed.test,REJECT", "MATCH,Renamed"},
		"dns": map[string]any{"nameserver-policy": []any{
			map[string]any{"domain": "a.test", "servers": []string{"1.1.1.1"}},
			map[string]any{"domain": "b.test", "servers": []string{"127.0.0.1"}},
		}},
	}}
	saved, _ := json.Marshal(p)
	q := p
	if err := q.updateSubscription(downloadedProfile{YAML: after}); err != nil {
		t.Fatal(err)
	}
	raw, err := rawProfile(q)
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(raw.Rule, []string{"DOMAIN,first.test,Local", "DOMAIN,new.test,Renamed", "DOMAIN,changed.test,REJECT", "MATCH,DIRECT"}) {
		t.Fatal(raw.Rule)
	}
	members, _ := stringList(raw.ProxyGroup[0]["proxies"])
	if len(raw.ProxyGroup) != 3 || !slices.Equal(members, []string{"Local", "Extra", "DIRECT"}) {
		t.Fatal(raw.ProxyGroup)
	}
	rows := dnsPolicyView(raw.DNS, func(in []string) []string { return in })
	if len(rows) != 3 || !sameValue(rows[0].(map[string]any)["servers"], []string{"8.8.4.4"}) || !sameValue(rows[1].(map[string]any)["servers"], []string{"127.0.0.1"}) {
		t.Fatal(rows)
	}
	if err := validateLibraryProfile(q); err != nil {
		t.Fatal(err)
	}
	collision := strings.ReplaceAll(after, "Extra", "Local")
	if err := q.updateSubscription(downloadedProfile{YAML: collision}); err == nil || q.YAML != after {
		t.Fatal("collision accepted")
	}
	if err := q.updateSubscription(downloadedProfile{YAML: DefaultProfile}); err == nil || q.YAML != after {
		t.Fatal("lost an edited group")
	}
	prev, _ := json.Marshal(p)
	if !bytes.Equal(prev, saved) {
		t.Fatal("modified prior snapshot")
	}
	p.Follow = false
	if err := p.updateSubscription(downloadedProfile{YAML: after}); err != nil || str(p.Overrides["proxy-groups"].([]any)[1].(map[string]any)["name"]) != "Gone" {
		t.Fatal("legacy policy changed")
	}
}

func TestFollowDuplicatesAndOrder(t *testing.T) {
	for _, c := range []struct{ base, local, next, want string }{
		{"ab", "ab", "bc", "bc"}, {"abm", "xbam", "yabm", "xybam"}, {"am", "xam", "yaxm", "xyam"}, {"abc", "ca", "abcd", "cda"}, {"abc", "xabz", "dabc", "xdabz"},
		{"aab", "aabz", "aabc", "aabzc"}, {"ab", "xb", "axb", "xb"},
	} {
		lines := func(s string) []string { return strings.Split(s, "") }
		got := mergeLines(lines(c.base), lines(c.local), lines(c.next), unchanged)
		if strings.Join(got, "") != c.want {
			t.Errorf("%+v got %v", c, got)
		}
	}
}

func TestSubscriptionUsageAndClone(t *testing.T) {
	u := parseUsage([]string{"Upload=0; download=200; total=1000;expire=1700000000; link=secret"}, time.Unix(2, 0))
	if u == nil || *u.Upload != 0 || *u.Total != 1000 || *u.Download != 200 || *u.Expire != 1700000000 || u.Checked != 2000 {
		t.Fatal(u)
	}
	if parseUsage([]string{"upload=-1; total=0; expire=8900000000000000;download=xx"}, time.Now()) != nil {
		t.Fatal("invalid metadata")
	}
	e := &Engine{home: t.TempDir(), profile: Profile{YAML: DefaultProfile, URL: "https://example.invalid/secret", Auto: true, Follow: true}, library: newLibrary()}
	fetch := func(context.Context, string) (downloadedProfile, error) {
		return downloadedProfile{YAML: DefaultProfile, Usage: u}, nil
	}
	result := testLibCall(t, e, libraryRequest{Action: "refresh", ID: e.library.Active}, false, fetch)
	b, _ := json.Marshal(result)
	if !bytes.Contains(b, []byte("download")) || bytes.Contains(b, []byte("secret")) || len(e.library.Entries[0].History) != 0 || e.profile.Usage == nil {
		t.Fatal(string(b))
	}
	testLibCall(t, e, libraryRequest{Action: "clone", ID: e.library.Active, Name: "办公"}, false, nil)
	x := e.library.Entries[1]
	if x.Saved.Auto || !x.Saved.Follow || x.Saved.URL != e.profile.URL || !e.profile.Auto || x.ID == e.library.Active {
		t.Fatal("invalid clone")
	}
	p := e.profile
	raw, _ := rawProfile(p)
	old, _ := e.profileView(p, raw)
	e.library.Active = x.ID
	view, _ := e.profileView(p, raw)
	if old["revision"] == view["revision"] {
		t.Fatal("an old draft could overwrite its clone")
	}
}

func TestDraftDoctorAndTrace(t *testing.T) {
	e := &Engine{home: t.TempDir(), profile: Profile{YAML: editorFixture, URL: "https://example.invalid/secret", Selections: map[string]string{"S1": "DIRECT"}}, library: newLibrary()}
	raw, err := rawProfile(e.profile)
	if err != nil {
		t.Fatal(err)
	}
	base, _ := e.profileView(e.profile, raw)
	invoke := func(req editorRequest, status int) map[string]any {
		t.Helper()
		req.Revision = str(base["revision"])
		b, _ := json.Marshal(req)
		w := httptest.NewRecorder()
		e.configEditor(w, httptest.NewRequest("POST", "/flowlens/config", bytes.NewReader(b)))
		if w.Code != status || strings.Contains(w.Body.String(), "fixture-secret") {
			t.Fatalf("status=%d response not safe or unexpected", w.Code)
		}
		var result struct{ Data map[string]any }
		_ = json.Unmarshal(w.Body.Bytes(), &result)
		return result.Data
	}
	rules := []string{"DOMAIN,other.test,REJECT", "PROCESS-NAME,demo,REJECT", "DST-PORT,443,S1", "MATCH,REJECT"}
	req := editorRequest{CheckOnly: true, Sample: &routeSample{Trace: true, Host: "test.example", Process: "sample", Port: 443}, Changes: map[string]any{"rules": rules}}
	sim := invoke(req, 200)["simulation"].(map[string]any)
	if sim["matched"] != float64(3) || sim["result"] != "S1" || !sameValue(sim["chain"], []string{"S1", "DIRECT"}) || sim["before"] == nil {
		t.Fatal(sim)
	}
	req.Sample.Process = "demo"
	if invoke(req, 200)["simulation"].(map[string]any)["result"] != "REJECT" {
		t.Fatal("app not matched")
	}
	req.Sample.Host = "https://x.invalid/tag"
	invoke(req, 400)
	req.Sample.Host = "example.test"
	req.Changes = map[string]any{"mode": "direct"}
	sim = invoke(req, 200)["simulation"].(map[string]any)
	if sim["result"] != "DIRECT" || sim["evaluated"] != float64(0) {
		t.Fatal(sim)
	}
	req.Changes = map[string]any{"rules": []string{"IP-CIDR,10.0.0.0/8,REJECT", "MATCH,DIRECT"}}
	if invoke(req, 200)["simulation"].(map[string]any)["complete"] != false {
		t.Fatal("missing IP masked")
	}
	req.Sample.IP = "10.0.0.1"
	if invoke(req, 200)["simulation"].(map[string]any)["result"] != "REJECT" {
		t.Fatal("IP not matched")
	}
	req.Sample = nil
	req.Inspect = true
	req.Changes = map[string]any{"rules": []string{"DOMAIN,a.test,DIRECT", "DOMAIN,a.test,REJECT", "MATCH,DIRECT", "MATCH,REJECT"}}
	check := invoke(req, 200)
	if check["valid"] != true || check["count"].(float64) < 2 {
		t.Fatal(check)
	}
	req.Changes = map[string]any{"rules": []string{"MATCH,missing"}}
	if invoke(req, 200)["valid"] != false {
		t.Fatal("invalid config passed")
	}
	req.CheckOnly = false
	invoke(req, 400)
	if e.profile.Overrides != nil {
		t.Fatal("mutated live config")
	}
}
