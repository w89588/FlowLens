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
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/tunnel"
)

const libYAML = "proxies:\n - {name: remote1, type: http, server: fake.test, port: 8443, password: lib-private}\nrules: [\"MATCH,DIRECT\"]\n"

func testLibCall(t *testing.T, e *Engine, r libraryRequest, fail bool, fetch fetchProfile) map[string]any {
	t.Helper()
	r.Revision = e.library.Revision
	data, err := e.libraryCommand(context.Background(), r, fetch)
	if fail != (err != nil) {
		t.Fatalf("action %s failed=%v, err=%v", r.Action, fail, err)
	}
	raw, _ := json.Marshal(data)
	if strings.Contains(string(raw), "lib-private") || strings.Contains(string(raw), "fake.test") {
		t.Fatal("credentials leaked")
	}
	if fail {
		return nil
	}
	return data.(map[string]any)
}
func TestLibraryMigrationAndFailures(t *testing.T) {
	e := &Engine{home: t.TempDir()}
	legacy := Profile{YAML: libYAML, URL: "https://example.test/lib-private", Auto: true, Overrides: map[string]any{"mode": "direct"}}
	encoded, _ := json.Marshal(legacy)
	path := filepath.Join(e.home, "routing.json")
	if err := os.WriteFile(path, encoded, 0600); err != nil {
		t.Fatal(err)
	}
	var err error
	e.profile, err = e.loadRouting()
	if err != nil || !sameValue(legacy, e.profile) {
		t.Fatal("migration failed", err)
	}
	onDisk, _ := os.ReadFile(path)
	if bytes.Contains(onDisk, []byte("lib-private")) || !bytes.HasPrefix(onDisk, []byte(localHeader)) {
		t.Fatal("plaintext remained")
	}
	for _, remote := range []bool{false, true} {
		rr := httptest.NewRecorder()
		e.dispatch(rr, httptest.NewRequest("GET", "/flowlens/library", nil), remote)
		if remote && rr.Code != 403 || !remote && rr.Code != 200 || strings.Contains(rr.Body.String(), "lib-private") {
			t.Fatal("metadata access")
		}
	}
	for _, req := range []libraryRequest{{Action: "create", Name: "错误", YAML: "x: y"}, {Action: "delete", ID: e.library.Active}, {Action: "create", Name: "默认配置", YAML: libYAML}, {Action: "create", Name: "无效", URL: "http://example.test"}} {
		testLibCall(t, e, req, true, e.fetchSubscription)
	}
	stale := e.library.Revision
	testLibCall(t, e, libraryRequest{Action: "rename", ID: e.library.Active, Name: "本机"}, false, nil)
	if _, err := e.libraryCommand(t.Context(), libraryRequest{Revision: stale, Action: "rename", ID: e.library.Active, Name: "过时"}, nil); !errors.Is(err, staleLibrary) {
		t.Fatal("stale mutation accepted")
	}
	if err = os.Mkdir(path+".new", 0700); err != nil {
		t.Fatal(err)
	}
	testLibCall(t, e, libraryRequest{Action: "create", Name: "写入失败", YAML: libYAML}, true, nil)
	if len(e.library.Entries) != 1 || e.library.Entries[0].Name != "本机" {
		t.Fatal("failed write changed state")
	}
	b, err := e.exportLibrary()
	if err != nil {
		t.Fatal(err)
	}
	invalid := bytes.Replace(b, []byte("MATCH,DIRECT"), []byte("MATCH,missing"), 1)
	if e.importLibrary(invalid) == nil || !sameValue(e.profile, legacy) {
		t.Fatal("damaged backup applied")
	}
}
func TestLibraryMergeRefreshHistory(t *testing.T) {
	e := &Engine{home: t.TempDir(), profile: Profile{YAML: editorFixture, Overrides: map[string]any{"ipv6": false}}, library: newLibrary()}
	current := libYAML
	fetch := func(context.Context, string) (downloadedProfile, error) { return downloadedProfile{YAML: current}, nil }
	call := func(c libraryRequest) map[string]any { return testLibCall(t, e, c, false, fetch) }
	call(libraryRequest{Action: "create", Name: "来源", URL: "https://example.test/lib-private", Auto: true})
	source := e.library.Entries[1].ID
	out := call(libraryRequest{Action: "merge", ID: e.library.Active, Other: source, Name: "副本"})
	if out["applied"] != false {
		t.Fatal("merge changed the active profile")
	}
	copyID := e.library.Entries[2].ID
	assertMerged := func(node string) {
		t.Helper()
		profile := e.library.find(copyID).Saved
		raw, err := rawProfile(*profile)
		if err != nil || profile.URL != "" || raw.IPv6 || len(raw.Proxy) != 2 || raw.Proxy[1]["name"] != node || len(raw.ProxyGroup) != 2 || raw.Rule[2] != "MATCH,S2" {
			t.Fatal("merge result wrong", err)
		}
	}
	assertMerged("remote1")
	current = strings.ReplaceAll(libYAML, "remote1", "remote2")
	e.refreshLibrary(t.Context(), fetch, time.Now().Add(refreshInterval+time.Minute))
	if !strings.Contains(e.library.find(source).Saved.YAML, "remote2") {
		t.Fatal("inactive subscription not refreshed")
	}
	assertMerged("remote1")
	call(libraryRequest{Action: "remerge", ID: copyID})
	assertMerged("remote2")
	hist := call(libraryRequest{Action: "history", ID: copyID})
	sid := str(hist["versions"].([]any)[0].(map[string]any)["id"])
	delta := call(libraryRequest{Action: "diff", ID: copyID, Snapshot: sid})
	if len(delta["rows"].([]any)) < 2 {
		t.Fatal("diff missing")
	}
	call(libraryRequest{Action: "rollback", ID: copyID, Snapshot: sid})
	assertMerged("remote1")
	current = strings.ReplaceAll(libYAML, "remote1", "P1")
	call(libraryRequest{Action: "refresh", ID: source})
	testLibCall(t, e, libraryRequest{Action: "remerge", ID: copyID}, true, nil)
	assertMerged("remote1")
	current = "bad YAML"
	testLibCall(t, e, libraryRequest{Action: "refresh", ID: source}, true, fetch)
	if !strings.Contains(e.library.find(source).Saved.YAML, "P1") {
		t.Fatal("bad subscription replaced valid contents")
	}
	for i := range 15 {
		call(libraryRequest{Action: "auto", ID: source, Auto: i%2 != 0})
	}
	if len(e.library.find(source).History) != libraryHistoryLimit {
		t.Fatal("history retention")
	}
	call(libraryRequest{Action: "clear-history", ID: source})
	call(libraryRequest{Action: "delete", ID: source})
	testLibCall(t, e, libraryRequest{Action: "remerge", ID: copyID}, true, nil)
	restore := &Engine{home: e.home}
	var err error
	restore.profile, err = restore.loadRouting()
	if err != nil || len(restore.library.Entries) != 2 || restore.profile.YAML != editorFixture || len(restore.library.find(copyID).History) != 2 {
		t.Fatal("restore failed", err)
	}
}
func TestLibraryConcurrentUpdate(t *testing.T) {
	e := &Engine{home: t.TempDir(), profile: Profile{YAML: DefaultProfile}, library: newLibrary()}
	testLibCall(t, e, libraryRequest{Action: "create", Name: "过期", URL: "https://example.test"}, true, func(context.Context, string) (downloadedProfile, error) {
		testLibCall(t, e, libraryRequest{Action: "rename", ID: e.library.Active, Name: "最新"}, false, nil)
		return downloadedProfile{YAML: libYAML}, nil
	})
	if len(e.library.Entries) != 1 || e.library.Entries[0].Name != "最新" {
		t.Fatal("late download overwrote a newer change")
	}
}

func testLibrarySwitch(t *testing.T, e *Engine) {
	before, err := e.exportLibrary()
	if err != nil {
		t.Fatal(err)
	}
	original := e.library.Active
	req := func(r libraryRequest) map[string]any { return testLibCall(t, e, r, false, nil) }
	req(libraryRequest{Action: "create", Name: "测试切换", YAML: "mode: direct\nrules: [\"MATCH,REJECT\"]\n"})
	id := e.library.Entries[len(e.library.Entries)-1].ID
	req(libraryRequest{Action: "switch", ID: id})
	if e.library.Active != id || tunnel.Mode() != tunnel.Direct {
		t.Fatal("switch did not take effect")
	}
	if err = e.setProfileMode("rule"); err != nil {
		t.Fatal(err)
	}
	snap := e.library.find(id).History[0]
	req(libraryRequest{Action: "rollback", ID: id, Snapshot: snap.ID})
	if tunnel.Mode() != tunnel.Direct || len(e.library.find(id).History) != 2 {
		t.Fatal("rollback did not take effect")
	}
	if err = e.importLibrary(before); err != nil {
		t.Fatal(err)
	}
	if e.library.Active != original || e.library.find(id) != nil {
		t.Fatal("restore failed")
	}
	old, err := os.ReadFile(filepath.Join(e.home, "routing.before-import.json"))
	if err != nil || !bytes.HasPrefix(old, []byte(localHeader)) {
		t.Fatal("previous library not backed up")
	}
}
