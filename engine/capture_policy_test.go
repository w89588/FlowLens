//go:build windows

package engine

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/mintfog/sniffy/internal/flow"
	"github.com/mintfog/sniffy/internal/service"
)

func TestArchiveGate(t *testing.T) {
	filters := displayFilters{
		"hosts": {"*.Example.test"}, "excludeHosts": {"blocked.example.test"},
		"apps": {"App Client.exe", "blocked.exe"}, "excludeApps": {"BLOCKED.exe"},
		"statuses": {"2xx", "404-409"}, "excludeStatuses": {"205", "404-405"},
		"methods": {"GET", "post"}, "excludeMethods": {"POST"},
		"paths": {"/api/"}, "excludePaths": {"/secret"},
	}
	g, err := compileArchivePolicy(archivePolicy{Mode: "matched", Filter: filters})
	if err != nil {
		t.Fatal(err)
	}
	filters["hosts"][0] = "*"
	sample := func() service.HTTPSessionDTO {
		return service.HTTPSessionDTO{ProcessName: "APP CLIENT.EXE", Request: service.HTTPRequestDTO{Method: "GET", URL: "https://api.example.test:443/API/items?q=/secret"}, Response: &service.HTTPResponseDTO{Status: 200}}
	}
	if !g.match(sample()) {
		t.Fatal("snapshot did not preserve original filters")
	}
	for i, deny := range []func(*service.HTTPSessionDTO){
		func(s *service.HTTPSessionDTO) { s.ProcessName = "" },
		func(s *service.HTTPSessionDTO) { s.ProcessName = "blocked.exe" },
		func(s *service.HTTPSessionDTO) { s.Request.URL = "https://example.test.invalid/api/items" },
		func(s *service.HTTPSessionDTO) { s.Request.URL = "https://blocked.example.test/api/items" },
		func(s *service.HTTPSessionDTO) { s.Request.URL = "https://example.test/api/%73ecret" },
		func(s *service.HTTPSessionDTO) { s.Request.Method = "POST" },
		func(s *service.HTTPSessionDTO) { s.Response = nil },
		func(s *service.HTTPSessionDTO) { s.Response.Status = 205 },
		func(s *service.HTTPSessionDTO) { s.Response.Status = 404 },
	} {
		row := sample()
		deny(&row)
		if g.match(row) {
			t.Fatalf("excluded case %d", i)
		}
	}
	for _, p := range []archivePolicy{{Mode: "matched"}, {Mode: "other"}, {Mode: "all", Days: -1}, {Mode: "matched", Filter: displayFilters{"statuses": {"401-300"}}}, {Mode: "matched", Filter: displayFilters{"hosts": {"*"}}}, {Mode: "matched", Filter: displayFilters{"methods": {"*"}}}} {
		if _, err := compileArchivePolicy(p); err == nil {
			t.Fatal("unsafe policy accepted")
		}
	}
}
func TestArchiveIndexAndUpgrade(t *testing.T) {
	e := &Engine{home: t.TempDir()}
	if err := e.writeRouting(captureSettingsFile, []byte(`{"archive":true,"projects":[{"name":"旧版","filter":{}}]}`)); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	e.startCaptureWorkspace(ctx)
	defer func() { cancel(); e.stopCaptureWorkspace() }()
	if !e.captureWorkspace.enabled.Load() || e.captureWorkspace.settings.Policy.Mode != "all" || e.captureWorkspace.settings.Projects[0].Name != "旧版" {
		t.Fatal("0.8 settings lost")
	}
	call := func(r workspaceRequest) map[string]any {
		t.Helper()
		out, err := e.workspaceCommand(r)
		if err != nil {
			t.Fatal(err)
		}
		return out.(map[string]any)
	}
	now := time.Now()
	var keys []string
	for i, stamp := range []time.Time{now.Add(-73 * time.Hour), now.Add(-time.Hour), now} {
		id := fmt.Sprintf("row%d", i)
		key := archiveKey(stamp.UnixMilli(), id)
		keys = append(keys, key)
		if err := e.saveArchivedSession(key, service.HTTPSessionDTO{ID: id, Request: service.HTTPRequestDTO{Method: "GET", URL: "https://unit.test/" + id, Body: strings.Repeat("X", 600<<10)}}); err != nil {
			t.Fatal(err)
		}
	}
	call(workspaceRequest{Action: "favorite", Key: keys[2], Group: "重要"})
	if call(workspaceRequest{Action: "list", Search: "ROW2"})["total"] != 1 || call(workspaceRequest{Action: "list", Favorites: true, Group: "重要"})["total"] != 1 {
		t.Fatal("indexed query failed")
	}
	call(workspaceRequest{Action: "policy", Policy: &archivePolicy{Mode: "all", Days: 3}})
	if call(workspaceRequest{Action: "list"})["total"] != 2 {
		t.Fatal("age retention failed")
	}
	call(workspaceRequest{Action: "policy", Policy: &archivePolicy{Mode: "all", MaxMiB: 1}})
	if call(workspaceRequest{Action: "list"})["total"] != 1 {
		t.Fatal("capacity retention failed")
	}
	if _, err := os.Stat(filepath.Join(e.home, captureDir, keys[2])); err != nil {
		t.Fatal("deleted newest")
	}
	restored := &Engine{home: e.home}
	index, err := restored.workspaceCommand(workspaceRequest{Action: "favorites"})
	if err != nil || index.(map[string]any)["pins"].(map[string]string)["row2"] != "重要" {
		t.Fatal("favorites not persisted")
	}
	call(workspaceRequest{Action: "clean", Until: now.UnixMilli() + 1})
	if len(call(workspaceRequest{Action: "favorites"})["pins"].(map[string]string)) != 0 {
		t.Fatal("orphaned favorite")
	}
}
func TestArchiveQueuePressure(t *testing.T) {
	e := &Engine{}
	c := &e.captureWorkspace
	c.queue = make(chan archiveJob, 1)
	c.enabled.Store(true)
	c.gate.Store(&archiveGate{})
	for range 90 {
		e.archiveFlow("stub")
	}
	if c.archiveStatus()["overflow"] != uint64(89) {
		t.Fatal("queue overflow not visible")
	}
}

// Focus on the cost of looking up a page once the encrypted directory has
// been indexed. No network, live session or user directory is needed.
func BenchmarkArchiveQueries(b *testing.B) {
	e := &Engine{home: b.TempDir()}
	if err := e.loadArchiveIndexLocked(); err != nil {
		b.Fatal(err)
	}
	const n = 20000
	idx := &e.captureWorkspace.files
	for i := range n {
		id := fmt.Sprint(i)
		at := 1700000000000 + int64(i)
		key := archiveKey(at, id)
		idx.insert(newArchiveFile(key, 512))
		idx.cache(key, archiveSummary(key, at, service.HTTPSessionDTO{ID: id, Request: service.HTTPRequestDTO{Method: "GET", URL: "https://test.invalid/item/" + id}}))
	}
	for _, q := range []struct{ name, search string }{{"warm-page", ""}, {"warm-search", "item/"}} {
		b.Run(q.name, func(b *testing.B) {
			b.ReportAllocs()
			for b.Loop() {
				out, err := e.captureArchive(workspaceRequest{Action: "list", Page: 3, Search: q.search})
				if err != nil || out.(map[string]any)["total"] != n {
					b.Fatal("unexpected result")
				}
			}
		})
	}
}

func TestArchiveInvalidPolicyFailsClosed(t *testing.T) {
	for _, raw := range []string{`null`, `{}`, `{"mode":"matched","days":1}`, `{"mode":"all","days":-1}`} {
		e := &Engine{home: t.TempDir()}
		if err := e.writeRouting(captureSettingsFile, []byte(`{"archive":true,"policy":`+raw+`}`)); err != nil {
			t.Fatal(err)
		}
		if err := os.Mkdir(filepath.Join(e.home, captureDir), 0700); err != nil {
			t.Fatal(err)
		}
		old := filepath.Join(e.home, captureDir, archiveKey(time.Now().Add(-72*time.Hour).UnixMilli(), "old"))
		if err := os.WriteFile(old, []byte("fixture"), 0600); err != nil {
			t.Fatal(err)
		}
		ctx, cancel := context.WithCancel(t.Context())
		e.startCaptureWorkspace(ctx)
		if e.captureWorkspace.enabled.Load() || e.captureWorkspace.gate.Load() != nil || e.captureWorkspace.problem == "" {
			t.Errorf("invalid policy widened: %s", raw)
		}
		if _, err := os.Stat(old); err != nil {
			t.Error("invalid policy removed existing archives")
		}
		cancel()
		e.stopCaptureWorkspace()
	}
}
func testArchivePolicyIO(t *testing.T, e *Engine) {
	original := e.captureWorkspace.settings.Policy
	t.Cleanup(func() {
		_, _ = e.workspaceCommand(workspaceRequest{Action: "enable", Enabled: false, Policy: &original})
	})
	p := archivePolicy{Mode: "matched", Filter: displayFilters{"apps": {"allowed.exe"}, "hosts": {"*.unit.test"}, "excludePaths": {"/denied"}}}
	if _, err := e.workspaceCommand(workspaceRequest{Action: "enable", Enabled: true, Policy: &p}); err != nil {
		t.Fatal(err)
	}
	p.Filter["apps"][0] = "ignored.exe"
	makeFlow := func(process, path string) *flow.Flow {
		f := flow.New("https")
		f.Request = &flow.Request{Method: "GET", Host: "unit.test", URL: "https://unit.test" + path}
		f.Response = &flow.Response{Status: 200}
		f.State = flow.StateCompleted
		e.history.add(Route{ID: e.history.next.Add(1), Flow: f.ID, Process: process})
		e.app.Service.RecordFlowCompleted(f)
		e.archiveSession(f.ID)
		return f
	}
	makeFlow("ignored.exe", "/ok")
	makeFlow("Allowed.exe", "/denied")
	allowed := makeFlow("allowed.exe", "/ok")
	deadline := time.Now().Add(3 * time.Second)
	for {
		file := filepath.Join(e.home, captureDir, archiveKey(allowed.Timing.RequestAt.UnixMilli(), allowed.ID))
		if _, err := os.Stat(file); err == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("matched event never persisted")
		}
		time.Sleep(time.Millisecond * 10)
	}
	old := e.captureWorkspace.gate.Load()
	next := archivePolicy{Mode: "matched", Filter: displayFilters{"hosts": {"other.invalid"}}}
	if _, err := e.workspaceCommand(workspaceRequest{Action: "policy", Policy: &next}); err != nil {
		t.Fatal(err)
	}
	var race sync.WaitGroup
	for i := range 8 {
		race.Go(func() {
			if i%2 == 0 {
				_, _ = e.workspaceCommand(workspaceRequest{Action: "policy", Policy: &next})
				return
			}
			key := archiveKey(time.Now().UnixMilli(), fmt.Sprint(i))
			if err := e.commitArchivedSession(key, service.HTTPSessionDTO{}, old, false); err != nil {
				t.Error(err)
			}
		})
	}
	race.Wait()
	makeFlow("allowed.exe", "/ok")
	e.recoverArchive()
	files, _ := os.ReadDir(filepath.Join(e.home, captureDir))
	if len(files) != 1 {
		t.Fatalf("expected one matching encrypted file, got %d", len(files))
	}
	data, err := e.workspaceCommand(workspaceRequest{Action: "list"})
	raw, _ := json.Marshal(data)
	if err != nil || !strings.Contains(string(raw), "allowed.exe") || strings.Contains(string(raw), "denied") {
		t.Fatal("archive not filtered")
	}
}
