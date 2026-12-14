//go:build windows

package engine

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/mintfog/sniffy/internal/flow"
	"github.com/mintfog/sniffy/internal/service"
)

func (e *Engine) archiveSession(id string) {
	e.consumeArchive(archiveJob{id: id, gate: e.captureWorkspace.gate.Load()})
}

func (e *Engine) saveArchivedSession(key string, row service.HTTPSessionDTO) error {
	return e.commitArchivedSession(key, row, e.captureWorkspace.gate.Load(), false)
}

func testCaptureWorkspace(t *testing.T, e *Engine) {
	call := func(r workspaceRequest) any {
		t.Helper()
		data, err := e.workspaceCommand(r)
		if err != nil {
			t.Fatal(err)
		}
		b, _ := json.Marshal(data)
		if strings.Contains(string(b), "private-value") {
			t.Fatal("project contents leaked")
		}
		return data
	}
	initial := len(e.app.Service.Rules())
	created := e.app.Service.CreateRule(&service.InterceptRule{Name: "private-value", Enabled: false})
	call(workspaceRequest{Action: "save", Name: "项目例子", Filter: displayFilters{"hosts": {"fixture.test"}}, WithRules: true})
	e.app.Service.DeleteRule(created.ID)
	call(workspaceRequest{Action: "apply", Name: "项目例子"})
	if len(e.app.Service.Rules()) != initial+1 {
		t.Fatal("project rules not loaded")
	}
	file, err := os.ReadFile(filepath.Join(e.home, "capture-filters.json"))
	if err != nil || !bytes.Contains(file, []byte("fixture.test")) {
		t.Fatal("filter not applied")
	}
	call(workspaceRequest{Action: "apply", Name: previousProject})
	if len(e.app.Service.Rules()) != initial {
		t.Fatal("undo backup failed")
	}
	call(workspaceRequest{Action: "delete", Name: "项目例子"})
	if _, err = e.workspaceCommand(workspaceRequest{Action: "apply", Name: "项目例子"}); err == nil {
		t.Fatal("deleted project applied")
	}
	// Inject synthetic completed events into the local bus. No connection is
	// opened. A request started before opt-in must never be archived.
	newFlow := func() *flow.Flow {
		f := flow.New("http")
		f.State = flow.StateCompleted
		f.Request = &flow.Request{URL: "http://fixture.test/body", Method: "GET", Host: "fixture.test"}
		f.Response = &flow.Response{Status: 200, Body: []byte("archive fixture"), Header: map[string][]string{"Content-Type": {"text/plain"}}}
		return f
	}
	prev := newFlow()
	prev.Timing.RequestAt = prev.Timing.RequestAt.Add(-time.Minute)
	call(workspaceRequest{Action: "enable", Enabled: true})
	e.app.Service.RecordFlowCompleted(prev)
	active := newFlow()
	e.app.Service.RecordFlowCompleted(active)
	key := archiveKey(active.Timing.RequestAt.UnixMilli(), active.ID)
	deadline := time.Now().Add(3 * time.Second)
	for {
		if _, err = os.Stat(filepath.Join(e.home, captureDir, key)); err == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("completed event not archived")
		}
		time.Sleep(10 * time.Millisecond)
	}
	e.archiveSession(prev.ID)
	if result := call(workspaceRequest{Action: "list"}).(map[string]any); result["total"] != 1 {
		t.Fatal("saved a flow outside opt-in")
	}
	call(workspaceRequest{Action: "clean", Until: time.Now().UnixMilli() + 1})
	e.archiveSession(active.ID)
	if result := call(workspaceRequest{Action: "list"}).(map[string]any); result["total"] != 0 {
		t.Fatal("deleted session returned")
	}
	call(workspaceRequest{Action: "enable", Enabled: false})
	testArchivePolicyIO(t, e)
}

func TestCaptureWorkspaceArchive(t *testing.T) {
	e := &Engine{home: t.TempDir()}
	ctx, cancel := context.WithCancel(t.Context())
	e.startCaptureWorkspace(ctx)
	defer func() { cancel(); e.stopCaptureWorkspace() }()
	e.archiveFlow("disabled")
	if e.captureWorkspace.enabled.Load() || len(e.captureWorkspace.queue) != 0 {
		t.Fatal("archive default")
	}
	for _, m := range []string{"GET", "POST"} {
		rr := httptest.NewRecorder()
		e.dispatch(rr, httptest.NewRequest(m, "/flowlens/workspace", strings.NewReader("{}")), true)
		if rr.Code != 403 {
			t.Fatal("paired device accessed capture workspace")
		}
	}
	cmd := func(q workspaceRequest) map[string]any {
		t.Helper()
		out, err := e.workspaceCommand(q)
		if err != nil {
			t.Fatal(err)
		}
		return out.(map[string]any)
	}
	cmd(workspaceRequest{Action: "enable", Enabled: true})
	if !e.captureWorkspace.enabled.Load() {
		t.Fatal("enable")
	}
	at := time.Now().UnixMilli()
	var key string
	for i := range 31 {
		id := fmt.Sprint(i)
		key = archiveKey(at+int64(i), id)
		err := e.saveArchivedSession(key, service.HTTPSessionDTO{ID: id, Request: service.HTTPRequestDTO{Method: "GET", URL: "https://example.test/fixture", Body: "private-value", Headers: map[string]string{"Cookie": "private-value"}}})
		if err != nil {
			t.Fatal(err)
		}
	}
	cmd(workspaceRequest{Action: "enable", Enabled: false})
	raw, _ := os.ReadFile(filepath.Join(e.home, captureDir, key))
	if !bytes.HasPrefix(raw, []byte(localHeader)) || bytes.Contains(raw, []byte("private-value")) {
		t.Fatal("plaintext history")
	}
	view := cmd(workspaceRequest{Action: "list", Page: 1})
	data, _ := json.Marshal(view)
	if view["total"] != 31 || len(view["rows"].([]any)) != 30 || bytes.Contains(data, []byte("private-value")) {
		t.Fatal("unsafe page")
	}
	page := cmd(workspaceRequest{Action: "list", Page: 2})
	if len(page["rows"].([]any)) != 1 {
		t.Fatal("pagination")
	}
	detail, err := e.readArchivedSession(key)
	if err != nil || detail.Request.Body != "private-value" {
		t.Fatal("decrypt")
	}
	for _, q := range []workspaceRequest{{Action: "read", Key: "../routing.json"}, {Action: "clean"}, {Action: "list", From: 8, Until: 7}} {
		if _, err = e.workspaceCommand(q); err == nil {
			t.Fatal("unsafe request")
		}
	}
	if cmd(workspaceRequest{Action: "clean", From: at + 1, Until: at + 30})["total"] != 29 {
		t.Fatal("range")
	}
	if cmd(workspaceRequest{Action: "list"})["total"] != 2 {
		t.Fatal("boundaries lost")
	}
	cmd(workspaceRequest{Action: "save", Name: "过滤方案", Filter: displayFilters{"apps": {"test.exe"}}})
	restored := &Engine{home: e.home}
	restoreCtx, stop := context.WithCancel(t.Context())
	restored.startCaptureWorkspace(restoreCtx)
	stop()
	restored.stopCaptureWorkspace()
	if len(restored.captureWorkspace.settings.Projects) != 1 || restored.captureWorkspace.settings.Archive {
		t.Fatal("settings persistence")
	}
}
