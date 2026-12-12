//go:build windows

package engine

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/mintfog/sniffy/internal/service"
)

func testArchiveStore(t *testing.T, home string) *Engine {
	t.Helper()
	e := &Engine{home: home}
	if _, err := e.workspaceCommand(workspaceRequest{Action: "enable", Enabled: true, Policy: &archivePolicy{Mode: "all"}}); err != nil {
		t.Fatal(err)
	}
	return e
}

func seedTestArchive(t *testing.T, e *Engine, id string, at int64) string {
	t.Helper()
	key := archiveKey(at, id)
	row := service.HTTPSessionDTO{ID: id, Request: service.HTTPRequestDTO{
		Method: "GET", URL: "https://fixture.invalid/record/" + id, Body: "private-body", Headers: map[string]string{"Cookie": "private-header"},
	}, ProcessName: "unit.exe", Response: &service.HTTPResponseDTO{Status: 204}}
	if err := e.saveArchivedSession(key, row); err != nil {
		t.Fatal(err)
	}
	return key
}

func scanResult(t *testing.T, e *Engine, q workspaceRequest) map[string]any {
	t.Helper()
	result, err := e.captureArchive(q)
	if err != nil {
		t.Fatal(err)
	}
	return result.(map[string]any)
}

func TestArchiveProgressivePaging(t *testing.T) {
	source := testArchiveStore(t, t.TempDir())
	const n = 137
	at := time.Now().UnixMilli()
	for i := range n {
		seedTestArchive(t, source, fmt.Sprint(i), at)
	}
	e := testArchiveStore(t, source.home)
	idx := &e.captureWorkspace.files
	if len(idx.terms) != 0 || len(idx.summaries) != 0 {
		t.Fatal("restoring read session contents")
	}
	q := workspaceRequest{Action: "list", Search: "never.test", Progressive: true}
	miss := scanResult(t, e, q)
	if miss["scanned"].(int) > archiveBatchSize || miss["more"] != true || len(miss["rows"].([]any)) != 0 {
		t.Fatal("unbounded cold miss")
	}
	q.Search = "UNIT.EXE"
	seen := map[string]bool{}
	for {
		page := scanResult(t, e, q)
		if q.Anchor == "" {
			q.Anchor = page["anchor"].(string)
			seedTestArchive(t, e, "newer", at+1)
		}
		raw, _ := json.Marshal(page)
		if bytes.Contains(raw, []byte("private-")) {
			t.Fatal("sensitive contents in archive summary")
		}
		for _, r := range page["rows"].([]any) {
			id := r.(map[string]any)["id"].(string)
			if seen[id] || id == "newer" {
				t.Fatal("duplicate or moved anchor")
			}
			seen[id] = true
		}
		if page["more"] != true {
			break
		}
		if page["cursor"] == q.Cursor {
			t.Fatal("stuck cursor")
		}
		q.Cursor = page["cursor"].(string)
	}
	if len(seen) != n {
		t.Fatalf("lost rows: %d", len(seen))
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := e.captureArchive(workspaceRequest{Action: "list", Progressive: true, ctx: ctx}); err == nil {
		t.Fatal("cancelled query proceeded")
	}
	for _, bad := range []workspaceRequest{{Action: "list", Cursor: "../x"}, {Action: "list", Limit: 31}, {Action: "clean", Anchor: "*", Until: at + 5}} {
		if _, err := e.captureArchive(bad); err == nil {
			t.Fatal("invalid query accepted")
		}
	}
	legacy := scanResult(t, e, workspaceRequest{Action: "list", Search: "fixture", Page: 4})
	if legacy["total"] != n+1 || len(legacy["rows"].([]any)) != archivePageSize {
		t.Fatal("exact-count compatibility")
	}
	clean := workspaceRequest{Action: "clean", Progressive: true, Until: at + 5, Anchor: q.Anchor}
	var removed int
	for {
		r := scanResult(t, e, clean)
		count := r["total"].(int)
		if count < 1 || count > archiveCleanBatch {
			t.Fatalf("bad batch size: %d", count)
		}
		removed += count
		if r["more"] != true {
			break
		}
	}
	if removed != n || len(idx.files) != 1 || idx.files[0].at != at+1 || len(idx.deleted) != 1 {
		t.Fatal("cleanup changed snapshot or grew tombstones")
	}
	if len(idx.terms) != 1 || len(idx.summaries) != 1 {
		t.Fatal("retained stale memory cache")
	}
}

func TestArchiveInterruptedCommitRecovery(t *testing.T) {
	e := testArchiveStore(t, t.TempDir())
	at := time.Now().UnixMilli()
	key := seedTestArchive(t, e, "missing", at)
	other := seedTestArchive(t, e, "kept", at+1)
	scanResult(t, e, workspaceRequest{Action: "favorite", Key: key, Group: "fixture"})
	dir := filepath.Join(e.home, captureDir)
	// A crash after deleting an encrypted record but before updating pins.
	if err := os.Remove(filepath.Join(dir, key)); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(filepath.Join(dir, other))
	if err != nil {
		t.Fatal(err)
	}
	swapped := archiveKey(at+2, "swapped")
	for name, content := range map[string][]byte{
		key + ".new": raw, swapped: raw, "untouched.new": []byte("unrelated"),
		archiveKey(at+3, "clear"): []byte(`{"id":"clear","request":{"url":"private-url"}}`),
	} {
		if err := os.WriteFile(filepath.Join(dir, name), content, 0600); err != nil {
			t.Fatal(err)
		}
	}
	restored := &Engine{home: e.home}
	page := scanResult(t, restored, workspaceRequest{Action: "list", Progressive: true})
	data, _ := json.Marshal(page)
	if page["total"] != 3 || strings.Count(string(data), "unavailable") != 2 || bytes.Contains(data, []byte("private-url")) {
		t.Fatalf("recovery accepted uncommitted or malformed data: %s", data)
	}
	if _, err := os.Stat(filepath.Join(dir, key+".new")); !os.IsNotExist(err) {
		t.Fatal("orphaned partial record")
	}
	if _, err := os.Stat(filepath.Join(dir, "untouched.new")); err != nil {
		t.Fatal("touched unrelated file")
	}
	if _, err := restored.readArchivedSession(swapped); err == nil {
		t.Fatal("accepted wrong record identity")
	}
	pins, err := os.ReadFile(filepath.Join(e.home, capturePins))
	if err != nil {
		t.Fatal(err)
	}
	decoded, err := restored.openSettings(pins)
	if err != nil || string(decoded) != "{}" {
		t.Fatal("orphan favorite not reconciled")
	}
	if len(restored.captureWorkspace.files.pins) != 0 {
		t.Fatal("stale pins in memory")
	}
}

func TestArchiveBoundedCacheAndRetention(t *testing.T) {
	e := &Engine{home: t.TempDir()}
	if err := e.loadArchiveIndexLocked(); err != nil {
		t.Fatal(err)
	}
	idx := &e.captureWorkspace.files
	now := time.Now()
	for i := range 700 {
		at := now.Add(-72*time.Hour).UnixMilli() + int64(i)
		id := fmt.Sprint(i)
		key := archiveKey(at, id)
		idx.insert(newArchiveFile(key, 1024))
		idx.cache(key, archiveSummary(key, at, service.HTTPSessionDTO{ID: id, Request: service.HTTPRequestDTO{URL: "https://fixture.invalid/" + id}}))
	}
	if len(idx.summaries) != 512 || len(idx.terms) != 700 || idx.summaries[idx.files[0].key] != nil {
		t.Fatal("summary cap did not evict oldest rows")
	}
	used := idx.termBytes
	idx.termBytes = 16<<20 - 1
	idx.cache("over-budget", archiveSummary("over-budget", 0, service.HTTPSessionDTO{ID: "temp", Request: service.HTTPRequestDTO{URL: "https://fixture.invalid/large"}}))
	if _, ok := idx.terms["over-budget"]; ok {
		t.Fatal("search key exceeded byte cap")
	}
	idx.termBytes = used
	idx.limits.Days = 1
	e.captureWorkspace.trim = make(chan struct{}, 1)
	for len(idx.files) > 0 {
		n := len(idx.files)
		if err := e.trimArchiveLocked(now); err != nil {
			t.Fatal(err)
		}
		if n-len(idx.files) != min(n, archiveCleanBatch) {
			t.Fatal("long-running automatic cleanup lock")
		}
		if len(idx.files) > 0 {
			select {
			case <-e.captureWorkspace.trim:
			default:
				t.Fatal("next cleanup was not scheduled")
			}
		}
	}
	if idx.termBytes != 0 || idx.bytes != 0 {
		t.Fatal("bytes remained after cleanup")
	}
}

func TestArchiveRecentIDsSurviveRotation(t *testing.T) {
	idx := archiveIndex{processed: map[string]bool{}, previous: map[string]bool{}}
	for i := range 20000 {
		idx.remember(string(rune(i)))
		if len(idx.processed)+len(idx.previous) > 8192 {
			t.Fatal("archive ID cache exceeded bound")
		}
		if i >= 2047 {
			oldest := string(rune(i - 2047))
			if !idx.processed[oldest] && !idx.previous[oldest] {
				t.Fatal("recovery would reprocess a recent session", i)
			}
		}
	}
}
