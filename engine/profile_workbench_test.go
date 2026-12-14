//go:build windows

package engine

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

func workbenchCall(t *testing.T, e *Engine, req map[string]any, status int) map[string]any {
	t.Helper()
	encoded, _ := json.Marshal(req)
	method := "POST"
	if req == nil {
		method = "GET"
	}
	rr := httptest.NewRecorder()
	e.configEditor(rr, httptest.NewRequest(method, "/flowlens/config", bytes.NewReader(encoded)))
	if rr.Code != status || strings.Contains(rr.Body.String(), "private-credential") {
		t.Fatalf("unexpected editor response status %d %s", rr.Code, rr.Body.String())
	}
	var result struct{ Data map[string]any }
	if json.Unmarshal(rr.Body.Bytes(), &result) != nil {
		t.Fatal("malformed response")
	}
	return result.Data
}

func testProfileTrialLifecycle(t *testing.T, e *Engine) {
	old, library := e.profile, e.copyLibrary()
	before := workbenchCall(t, e, nil, 200)
	revision := before["revision"]
	start := func() map[string]any {
		return workbenchCall(t, e, map[string]any{"revision": revision, "changes": map[string]any{"mode": "direct"}, "trialSeconds": 30}, 200)
	}
	path := filepath.Join(e.home, "routing.json")
	disk, _ := os.ReadFile(path)
	e.ruleStats.rules[0].Match(&C.Metadata{}, C.RuleMatchHelper{})
	origin := e.ruleStats.started
	generation := e.health.generation()
	current := start()
	if e.health.generation() == generation {
		t.Fatal("trial did not isolate connectivity probes")
	}
	if current["trialUntil"].(float64) <= 0 || tunnel.Mode() != tunnel.Direct {
		t.Fatal("missing live candidate")
	}
	if b, _ := os.ReadFile(path); !bytes.Equal(b, disk) {
		t.Fatal("unconfirmed trial persisted")
	}
	if _, err := e.libraryCommand(t.Context(), libraryRequest{Action: "rename", ID: library.Active, Name: "test", Revision: library.Revision}, nil); !errors.Is(err, errTrialActive) {
		t.Fatal("trial failed to guard library")
	}
	finish := func(action string, wantStatus int) map[string]any {
		return workbenchCall(t, e, map[string]any{"revision": current["revision"], "trialUntil": current["trialUntil"], "trialAction": action}, wantStatus)
	}
	finish("revert", 200)
	stats := e.ruleStats.view("").(map[string]any)
	if stats["since"] != origin || stats["hits"].(map[int]uint64)[0] == 0 {
		t.Fatal("trial rollback reset rule counters or their original start time")
	}
	if !sameRouting(old, e.profile) || e.trialUntil() != 0 || tunnel.Mode() != tunnel.Rule {
		t.Fatal("trial rollback failed")
	}
	finish("keep", 400)
	current = start()
	e.mu.Lock()
	e.trial.timer.Reset(10 * time.Millisecond)
	e.mu.Unlock()
	deadline := time.Now().Add(3 * time.Second)
	for {
		e.mu.Lock()
		done := e.trial == nil
		e.mu.Unlock()
		if done {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("trial timer failed")
		}
		time.Sleep(10 * time.Millisecond)
	}
	if !sameRouting(old, e.profile) || tunnel.Mode() != tunnel.Rule {
		t.Fatal("timed rollback failed")
	}
	current = start()
	kept := finish("keep", 200)
	undo := kept["undo"].(map[string]any)
	if tunnel.Mode() != tunnel.Direct || e.trialUntil() != 0 {
		t.Fatal("trial not kept")
	}
	testLibCall(t, e, libraryRequest{Action: "rollback", ID: library.Active, Snapshot: str(undo["snapshot"])}, false, nil)
	if !sameRouting(old, e.profile) || tunnel.Mode() != tunnel.Rule {
		t.Fatal("one click undo failed")
	}
	if err := e.saveLibrary(old, library); err != nil {
		t.Fatal(err)
	}
	t.Run("empty-group-rollback", func(t *testing.T) {
		provider := []byte("proxies:\n - {name: local-copy, type: http, server: 192.0.2.1, port: 443}\n")
		for _, file := range []string{"good.yaml", "filtered.yaml"} {
			if err := os.WriteFile(filepath.Join(C.Path.HomeDir(), file), provider, 0600); err != nil {
				t.Fatal(err)
			}
		}
		filtered := Profile{YAML: "mode: direct\nproxy-providers:\n  Only: {type: file, path: ./filtered.yaml}\nproxy-groups:\n - {name: Main, type: select, use: [Only], filter: ^Nobody$}\nrules: [\"MATCH,Main\"]\n"}
		prev := e.liveConfig
		e.liveConfig, e.profile = nil, Profile{}
		err := e.apply(filtered, false)
		if err == nil || !strings.Contains(err.Error(), "proxy-groups[0]") || e.warning == "" || tunnel.Status() == tunnel.Running || e.liveConfig != nil {
			t.Fatalf("failed initial load must not start traffic: %v", err)
		}
		if err := e.start(0, false); err == nil || err.Error() != e.warning {
			t.Fatal("a failed initial provider must block listener startup")
		}
		closeProviders(prev)
		good := Profile{YAML: strings.ReplaceAll(strings.ReplaceAll(strings.ReplaceAll(filtered.YAML, "filtered.yaml", "good.yaml"), "^Nobody$", "^local"), "mode: direct", "mode: rule")}
		if err := e.apply(good, false); err != nil {
			t.Fatal(err)
		}
		prev = e.liveConfig
		if err := os.Remove(filepath.Join(C.Path.HomeDir(), "good.yaml")); err != nil {
			t.Fatal(err)
		}
		saved, _ := os.ReadFile(path)
		origin := e.ruleStats.started
		if err := e.apply(filtered, true); err == nil {
			t.Fatal("filter silently switched to direct")
		}
		if e.ruleStats.started != origin {
			t.Fatal("provider rollback lost accounting period")
		}
		if e.liveConfig != prev || !sameRouting(e.profile, good) || tunnel.Status() != tunnel.Running || tunnel.Mode() != tunnel.Rule || e.warning != "" || tunnel.Providers()["Only"].Count() != 1 {
			t.Fatal("failed to preserve already loaded provider offline")
		}
		if b, _ := os.ReadFile(path); !bytes.Equal(saved, b) {
			t.Fatal("failed provider changed committed library")
		}
		if err := e.beginTrial(old, 30); err != nil {
			t.Fatal(err)
		}
		if err := e.finishTrial(false); err != nil || e.liveConfig != prev || tunnel.Providers()["Only"].Count() != 1 {
			t.Fatal("offline rollback lost loaded provider")
		}
		if err := e.apply(old, false); err != nil {
			t.Fatal(err)
		}
	})
}

func TestProfileRejectsStaleNodeSelection(t *testing.T) {
	e := &Engine{}
	e.library.Revision = "new"
	w := httptest.NewRecorder()
	r := httptest.NewRequest("POST", "/flowlens/select", strings.NewReader(`{"group":"Main","name":"Node","revision":"old"}`))
	e.dispatch(w, r, false)
	if w.Code != 400 || !strings.Contains(w.Body.String(), staleLibrary.Error()) || len(e.profile.Selections) != 0 || e.library.Revision != "new" {
		t.Fatalf("stale node selection did not fail before accessing the new profile: %d %s", w.Code, w.Body.String())
	}
}

func TestProfileProviderIsolation(t *testing.T) {
	home := t.TempDir()
	prev := C.Path.HomeDir()
	C.SetHomeDir(home)
	defer C.SetHomeDir(prev)
	static := Profile{YAML: "proxies:\n - {name: A, type: http, server: 192.0.2.1, port: 443}\nproxy-groups:\n - {name: Main, type: select, include-all-proxies: true, filter: ^Nobody$}\nrules: [\"MATCH,Main\"]\n"}
	if err := validateLibraryProfile(static); err == nil || !strings.Contains(err.Error(), "proxy-groups[0]") {
		t.Fatalf("invalid static group fallback: %v", err)
	}
	static.YAML = strings.Replace(static.YAML, "filter:", "empty-fallback: REJECT, filter:", 1)
	if err := validateLibraryProfile(static); err != nil {
		t.Fatal("explicit fallback policy must be retained")
	}
	p := Profile{YAML: `proxy-providers:
  A: {type: file, path: ./missing.yaml}
proxy-groups:
  - {name: Main, type: select, use: [A]}
rules: ["MATCH,Main"]
`}
	if err := validateLibraryProfile(p); err == nil || strings.Contains(err.Error(), "missing.yaml") {
		t.Fatal("missing dependency not safely rejected")
	}
	contents := []byte("proxies:\n - {name: SourceA, type: http, server: 192.0.2.1, port: 443, password: private-credential}\n")
	if err := os.WriteFile(filepath.Join(home, "missing.yaml"), contents, 0600); err != nil {
		t.Fatal(err)
	}
	if err := validateLibraryProfile(p); err != nil {
		t.Fatal(err)
	}
	p.YAML = strings.Replace(p.YAML, "type: file", "type: http, url: https://example.invalid/a", 1)
	type testProvider interface {
		SideUpdate([]byte) ([]C.Proxy, bool, error)
	}
	load := func(id string, p Profile) (string, testProvider) {
		cfg, err := compileScopedProfile(p, id)
		if err != nil {
			t.Fatal(err)
		}
		if cfg.General.ETagSupport {
			t.Fatal("URL-keyed upstream cache enabled")
		}
		provider := cfg.Providers["A"]
		return provider.(managedProvider).Vehicle().Path(), provider.(testProvider)
	}
	a, pd := load("one", p)
	b, _ := load("two", p)
	p.YAML = strings.Replace(p.YAML, "invalid/a", "invalid/b", 1)
	c, _ := load("one", p)
	if a == b || a == c || filepath.Dir(a) != filepath.Join(home, "provider-cache") {
		t.Fatal("cache collision")
	}
	if _, _, err := pd.SideUpdate(contents); err != nil {
		t.Fatal(err)
	}
	enc, err := os.ReadFile(a)
	if err != nil || bytes.Contains(enc, []byte("private-credential")) || !bytes.HasPrefix(enc, []byte(providerCacheHeader)) {
		t.Fatal("unsealed cache")
	}
	if data, err := readProviderCache(a); err != nil || !bytes.Equal(data, contents) {
		t.Fatal("cache restore", err)
	}
	if os.WriteFile(c, enc, 0600) != nil {
		t.Fatal("could not copy fixture")
	}
	if _, err := readProviderCache(c); err == nil {
		t.Fatal("cache was not bound to source")
	}
	missingRule := Profile{YAML: "rule-providers:\n  RS: {type: file, behavior: domain, path: ./missing-rules.yaml}\nrules: [\"RULE-SET,RS,REJECT\",\"MATCH,DIRECT\"]\n"}
	if _, err := inspectProfileDocument(libraryRequest{Format: "yaml", YAML: missingRule.YAML}); err == nil || !strings.Contains(err.Error(), "依赖文件") {
		t.Fatal("file preview accepted missing rule set", err)
	}
	remoteRule := Profile{YAML: strings.Replace(missingRule.YAML, "type: file", "type: http, url: https://example.invalid/rs", 1)}
	cfg, err := compileScopedProfile(remoteRule, "one")
	if err != nil {
		t.Fatal(err)
	}
	rulePath := cfg.RuleProviders["RS"].(managedProvider).Vehicle().Path()
	if filepath.Dir(rulePath) != filepath.Join(home, "provider-cache") || rulePath == a {
		t.Fatal("rule provider path isolation")
	}
}

func TestProfileRenameAndCompare(t *testing.T) {
	e := &Engine{home: t.TempDir(), library: newLibrary()}
	p := Profile{YAML: `dns:
  enable: true
  nameserver: ["https://dns.example.invalid/dns-query#A"]
  nameserver-policy:
    '+.abc.test': "https://dns.example.invalid/dns-query#A"
proxy-groups:
  - {name: A, type: select, proxies: [DIRECT,REJECT]}
  - {name: B, type: select, proxies: [DIRECT]}
  - {name: Main, type: select, proxies: [A]}
rules: ["DOMAIN,example.invalid,A","MATCH,Main"]
`, Selections: map[string]string{"A": "REJECT", "Main": "A"}}
	e.profile = p
	raw, err := rawProfile(p)
	if err != nil {
		t.Fatal(err)
	}
	view, secrets := e.profileView(p, raw)
	groups := []any{
		map[string]any{"name": "B", "originalName": "A"},
		map[string]any{"name": "C", "originalName": "B"},
		map[string]any{"name": "Main", "originalName": "Main", "proxies": []string{"B"}},
	}
	edits := map[string]any{"proxy-groups": groups, "rules": []string{"DOMAIN,example.invalid,B", "DOMAIN,another.invalid,DIRECT", "MATCH,Main"}}
	p.Overrides, err = editOverrides(nil, edits, view, secrets)
	if err != nil {
		t.Fatal(err)
	}
	raw, err = rawProfile(p)
	if err != nil {
		t.Fatal(err)
	}
	cfg, err := compileProfile(p)
	if err != nil {
		t.Fatal(err)
	}
	names, _ := stringList(raw.ProxyGroup[2]["proxies"])
	if names[0] != "B" || raw.Rule[0] != "DOMAIN,example.invalid,B" || cfg.DNS.NameServer[0].ProxyName != "B" || cfg.DNS.NameServerPolicy[0].NameServers[0].ProxyName != "B" {
		t.Fatal("rename affected exit", raw.Rule, names)
	}
	selected := migrateSelections(p.Selections, groupRenames(groups, false))
	if selected["Main"] != "B" || selected["B"] != "REJECT" {
		t.Fatal("selection lost")
	}
	dnsAfter := map[string]any{"dns": map[string]any{
		"nameserver":        []string{"https://dns.example.invalid/dns-query#B"},
		"nameserver-policy": []any{map[string]any{"domain": "a.test", "servers": []string{"https://dns.example.invalid/dns-query#B"}}},
	}}
	edited := p
	edited.Overrides, err = editOverrides(p.Overrides, dnsAfter, view, secrets)
	if err != nil {
		t.Fatal(err)
	}
	cfg, err = compileProfile(edited)
	if err != nil || cfg.DNS.NameServer[0].ProxyName != "B" || cfg.DNS.NameServerPolicy[0].NameServers[0].ProxyName != "B" {
		t.Fatalf("DNS outbound moved again on round trip: %v", err)
	}
	req := map[string]any{"revision": view["revision"], "checkOnly": true, "changes": edits, "compare": []any{map[string]any{"host": "example.invalid"}}}
	response := workbenchCall(t, e, req, 200)
	row := response["comparison"].([]any)[0].(map[string]any)
	chain, _ := stringList(row["after"].(map[string]any)["chain"])
	if !slices.Equal(chain, []string{"B", "REJECT"}) {
		t.Fatal(chain)
	}
	req["checkOnly"] = false
	workbenchCall(t, e, req, 400)
	p.Follow = true
	if err := p.updateSubscription(downloadedProfile{YAML: strings.Replace(p.YAML, "proxies: [A]", "proxies: [REJECT, A]", 1)}); err != nil {
		t.Fatal(err)
	}
	raw, err = rawProfile(p)
	if err != nil {
		t.Fatal(err)
	}
	names, _ = stringList(raw.ProxyGroup[2]["proxies"])
	if !slices.Equal(names, []string{"REJECT", "B"}) {
		t.Fatal("incorrect upstream order", names)
	}
}

func TestProfileMetadataAndCurrentBackup(t *testing.T) {
	e := &Engine{home: t.TempDir(), library: newLibrary(), profile: Profile{YAML: DefaultProfile, URL: "https://example.invalid", Follow: true, Overrides: map[string]any{"ipv6": true, "mode": "direct"}}}
	prior := workbenchCall(t, e, nil, 200)
	fetch := func(context.Context, string) (downloadedProfile, error) {
		return downloadedProfile{YAML: DefaultProfile}, nil
	}
	for _, action := range []string{"refresh", "auto"} {
		got := testLibCall(t, e, libraryRequest{Action: action, ID: e.library.Active, Auto: true}, false, fetch)
		if got["applied"] != false || prior["revision"] != workbenchCall(t, e, nil, 200)["revision"] {
			t.Fatal("metadata update invalidated draft")
		}
	}
	preview := workbenchCall(t, e, map[string]any{"revision": prior["revision"], "checkOnly": true, "restore": []string{"mode"}}, 200)
	if preview["mode"] != "rule" || preview["ipv6"] != true || e.profile.Overrides["mode"] != "direct" {
		t.Fatal("selective reset did not stay in preview")
	}
	testLibCall(t, e, libraryRequest{Action: "clone", ID: e.library.Active, Name: "copy"}, false, nil)
	b, err := e.exportProfiles(true)
	if err != nil {
		t.Fatal(err)
	}
	in, err := decodeRouting(b)
	if err != nil || len(in.Library.Entries) != 1 || len(in.Library.Entries[0].History) != 0 || !sameRouting(e.profile, in.Profile) || len(e.library.Entries) != 2 {
		t.Fatal("bad current-only backup", err)
	}
}
