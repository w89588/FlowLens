//go:build windows

package engine

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/mintfog/sniffy/internal/flow"
	"github.com/mintfog/sniffy/internal/service"
)

type mcpResult struct {
	Result struct {
		Tools   []struct{ Name string }
		IsError bool
		Content []struct{ Text string }
	}
	Error json.RawMessage
}

func testMCPPermissions(t *testing.T, e *Engine, api apiFunc, active map[string]any) {
	const path = "/flowlens/mcp/permissions"
	key := active["token"].(string)
	revision := active["revision"].(string)
	raw := func(x any) string {
		b, err := json.Marshal(x)
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}
	grant := func(groups ...string) {
		t.Helper()
		if groups == nil {
			groups = []string{}
		}
		body := raw(map[string]any{"revision": revision, "permissions": groups})
		var res struct {
			Data struct {
				Token, Revision string
				Permissions     []string
			}
		}
		if err := json.Unmarshal([]byte(api("POST", path, body, 200)), &res); err != nil {
			t.Fatal(err)
		}
		if res.Data.Token != key || len(res.Data.Permissions) != len(groups) {
			t.Fatal("permission update replaced the key or ignored grants")
		}
		if res.Data.Revision != revision {
			api("POST", path, body, 400)
		}
		revision = res.Data.Revision
	}
	rpc := func(method string, params any) mcpResult {
		t.Helper()
		body := raw(map[string]any{"jsonrpc": "2.0", "id": 1, "method": method, "params": params})
		req, _ := http.NewRequest("POST", "http://"+e.addr+"/mcp", strings.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Accept", "application/json, text/event-stream")
		req.Header.Set("Authorization", "Bearer "+key)
		resp, err := (&http.Client{Timeout: 8 * time.Second}).Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		data, _ := io.ReadAll(resp.Body)
		var out mcpResult
		for line := range strings.SplitSeq(string(data), "\n") {
			line = strings.TrimSpace(strings.TrimPrefix(line, "data:"))
			if strings.HasPrefix(line, "{") && json.Unmarshal([]byte(line), &out) == nil {
				return out
			}
		}
		t.Fatalf("bad MCP response %d: %.350s", resp.StatusCode, data)
		return out
	}
	list := func(groups ...string) {
		t.Helper()
		var got, want []string
		for _, g := range mcpGroups {
			if g.ID == "read" || slices.Contains(groups, g.ID) {
				want = append(want, g.Tools...)
			}
		}
		for _, tool := range rpc("tools/list", map[string]any{}).Result.Tools {
			got = append(got, tool.Name)
		}
		slices.Sort(got)
		slices.Sort(want)
		if !slices.Equal(got, want) {
			t.Fatalf("grants %v, got %v, want %v", groups, got, want)
		}
	}
	call := func(tool, args string, success bool) string {
		t.Helper()
		out := rpc("tools/call", map[string]any{"name": tool, "arguments": json.RawMessage(args)})
		if success != (len(out.Error) == 0 && !out.Result.IsError) {
			t.Fatalf("%s success=%t: %.600s", tool, success, raw(out))
		}
		if len(out.Result.Content) == 0 {
			return ""
		}
		return out.Result.Content[0].Text
	}
	for _, groups := range []string{`null`, `["read"]`, `["sessions","sessions"]`, `["admin"]`} {
		api("POST", path, `{"revision":"`+revision+`","permissions":`+groups+`}`, 400)
	}
	for _, remote := range []bool{false, true} {
		r := httptest.NewRequest("POST", "http://"+e.addr+path, strings.NewReader(`{"revision":"`+revision+`","permissions":["network"]}`))
		r.Header.Set("Authorization", "Bearer "+key)
		w := httptest.NewRecorder()
		if remote {
			e.dispatch(w, r, true)
		} else {
			e.serve(w, r)
		}
		if w.Code != map[bool]int{true: 403, false: 401}[remote] {
			t.Fatal("management access leaked", w.Code)
		}
	}
	list()
	for _, name := range []string{"get_capture_state", "get_https_debug", "list_connections", "list_breakpoints"} {
		call(name, "{}", true)
	}
	call("set_capture_scope", `{"mode":"all"}`, false)
	for _, group := range mcpGroups[1:] {
		grant(group.ID)
		list(group.ID)
	}
	grant("workspace")
	call("manage_requests", `{"action":"clean"}`, false)
	call("manage_capture_project", `{"action":"save","name":"mcp","withRules":true}`, false)
	if _, err := e.workspaceCommand(workspaceRequest{Action: "save", Name: "mcp", Filter: displayFilters{}, WithRules: true}); err != nil {
		t.Fatal(err)
	}
	call("manage_capture_project", `{"action":"apply","name":"mcp"}`, false)

	var all []string
	for _, g := range mcpGroups[1:] {
		all = append(all, g.ID)
	}
	grant(all...)
	list(all...)
	if s := call("get_status", "{}", true); !strings.Contains(s, "FlowLens") || !strings.Contains(s, "localRules") || strings.Contains(s, key) {
		t.Fatal("wrong runtime status")
	}
	loopback := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write([]byte("mcp-loopback-result")) }))
	defer loopback.Close()
	if result := call("send_request", raw(map[string]any{"url": loopback.URL + "/fixture"}), true); !strings.Contains(result, "mcp-loopback-result") {
		t.Fatalf("missing synthetic response %.300s", result)
	}
	call("manage_archive", `{"action":"enable","enabled":true}`, true)
	fixture := flow.New("https")
	fixture.State = flow.StateCompleted
	fixture.Request = &flow.Request{URL: "https://fixture.test/ok?token=private-marker", Host: "fixture.test", Method: "GET", Header: http.Header{"Authorization": {"Bearer private-marker"}}}
	fixture.Response = &flow.Response{Status: 200, Header: http.Header{"Set-Cookie": {"id=private-marker"}, "Content-Type": {"application/json"}}, Body: []byte(`{"password":"private-marker","ok":true}`)}
	e.app.Service.RecordFlowCompleted(fixture)
	archiveID := archiveKey(fixture.Timing.RequestAt.UnixMilli(), fixture.ID)
	e.archiveSession(fixture.ID)
	for _, args := range []string{`{"action":"list"}`, `{"action":"read","key":"` + archiveID + `"}`} {
		if s := call("manage_archive", args, true); strings.Contains(s, "private-marker") || !strings.Contains(s, fixture.ID) {
			t.Fatalf("archive missing or unredacted: %.380s", s)
		}
	}
	call("manage_archive", `{"action":"favorite","key":"`+archiveID+`","group":"测试"}`, true)
	call("manage_archive", `{"action":"favorite","key":"`+archiveID+`","group":""}`, true)
	call("manage_archive", raw(map[string]any{"action": "clean", "confirm": true, "until": time.Now().UnixMilli() + 1}), true)
	call("manage_archive", `{"action":"enable","enabled":false}`, true)
	ids := `["` + fixture.ID + `"]`
	call("mark_sessions", `{"ids":`+ids+`,"starred":true,"color":"blue"}`, true)
	if marks := api("GET", "/flowlens/session-marks", "", 200); !strings.Contains(marks, "blue") || !strings.Contains(marks, fixture.ID) {
		t.Fatal("workbench can't see MCP marks")
	}
	api("POST", "/flowlens/session-marks", `{"ids":`+ids+`,"color":"green"}`, 200)
	if marks := call("mark_sessions", "{}", true); !strings.Contains(marks, "green") || !strings.Contains(marks, "true") {
		t.Fatal("marks not shared")
	}
	exported := call("export_har", `{"ids":`+ids+`}`, true)
	var archive struct{ HAR string }
	if strings.Contains(exported, "private-marker") || json.Unmarshal([]byte(exported), &archive) != nil || !strings.Contains(archive.HAR, "fixture.test") {
		t.Fatal("invalid or unredacted HAR")
	}
	call("import_har", raw(map[string]any{"har": archive.HAR}), true)
	call("delete_session", `{"id":"`+fixture.ID+`"}`, true)
	if strings.Contains(call("mark_sessions", "{}", true), fixture.ID) {
		t.Fatal("deleted session marks retained")
	}
	call("manage_capture_project", `{"action":"delete","name":"mcp"}`, true)
	call("manage_requests", `{"action":"request-save","template":{"name":"本机测试","group":"MCP","method":"GET","url":"https://fixture.test/example"}}`, true)
	if !strings.Contains(call("manage_requests", `{"action":"collections"}`, true), "fixture.test") {
		t.Fatal("request not saved")
	}
	call("manage_archive", `{"action":"list"}`, true)
	call("manage_archive", `{"action":"clean","until":123}`, false)
	call("manage_archive", `{"action":"apply"}`, false)
	call("set_capture_filters", `{"filter":{"wrong":[]}}`, false)
	call("set_capture_filters", `{"filter":{"hosts":["fixture.test"]}}`, true)
	if !strings.Contains(call("get_capture_state", "{}", true), "fixture.test") {
		t.Fatal("filters not saved")
	}
	call("set_capture_filters", `{"filter":{}}`, true)
	call("clear_sessions", `{"confirm":false}`, false)
	oldScope := *e.capture.Load()
	oldHTTPS := e.https
	call("set_capture_scope", `{"mode":"scope","hosts":["fixture.test"]}`, true)
	call("set_https_debug", `{"enabled":true,"mode":"allow","allow":[],"deny":[]}`, false)
	call("set_https_debug", `{"enabled":true,"mode":"allow","allow":["fixture.test"],"deny":[]}`, true)
	grant("sessions")
	call("set_capture_scope", `{"mode":"all"}`, false)
	call("set_capture_scope", `{"mode":"all","decrypt":["*"]}`, false)
	grant(all...)
	call("set_https_debug", raw(oldHTTPS), true)
	e.mu.Lock()
	err := e.setCapture(oldScope)
	e.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	call("save_plugin", `{"id":"mcp_test","name":"MCP fixture","source":"function onRequest(f) {}","enabled":false}`, true)
	call("save_plugin", `{"id":"mcp_test","name":"Updated fixture"}`, true)
	call("clear_plugin_logs", `{"id":"mcp_test"}`, true)
	call("delete_plugin", `{"id":"mcp_test"}`, true)
	call("save_rule", `{"name":"MCP test","enabled":false,"conditions":[{"type":"url_host","operator":"equals","value":"fixture.test"}],"actions":[{"type":"block","statusCode":451}]}`, true)
	local := e.app.Service.CreateRule(&service.InterceptRule{Name: "local", Enabled: false, LogicOperator: "AND", Conditions: []service.InterceptCondition{{Type: "url_path", Operator: "contains", Value: "/fixture"}}, Actions: []service.InterceptAction{{Type: "block", Parameters: map[string]any{"statusCode": 451}}}})
	grant("rules")
	call("save_rule", `{"id":"`+local.ID+`","enabled":true}`, false)
	call("delete_rule", `{"id":"`+local.ID+`"}`, false)
	call("edit_local_rule", `{"action":"update","enabled":true,"id":"`+local.ID+`"}`, false)
	if r, ok := e.app.Service.Rule(local.ID); !ok || r.Enabled {
		t.Fatal("agent-only access changed a user rule")
	}
	grant(all...)
	call("edit_local_rule", `{"action":"update","name":" ","id":"`+local.ID+`"}`, false)
	call("edit_local_rule", `{"action":"update","name":"new name","id":"`+local.ID+`"}`, true)
	if r, ok := e.app.Service.Rule(local.ID); !ok || r.Name != "new name" {
		t.Fatal("local rule did not change")
	}
	call("edit_local_rule", `{"action":"delete","confirm":true,"id":"`+local.ID+`"}`, true)

	bp := e.app.Pipeline.Breakpoints()
	call("save_breakpoint", `{"url":"https://fixture.test/","onRequest":true,"enabled":false}`, true)
	rules := bp.ListRules()
	id := rules[len(rules)-1].ID
	call("save_breakpoint", `{"id":"`+id+`","enabled":true}`, true)
	f := flow.New("https")
	f.Request = &flow.Request{Host: "fixture.test", URL: "https://fixture.test/?token=private-marker", Method: "GET", Header: http.Header{"Authorization": {"Bearer private-marker"}}}
	done := make(chan bool, 1)
	go func() { done <- bp.Pause(f, flow.PhaseRequest) }()
	defer bp.Abort(f.ID)
	for deadline := time.Now().Add(2 * time.Second); len(bp.List()) == 0 && time.Now().Before(deadline); {
		time.Sleep(time.Millisecond)
	}
	if s := call("list_breakpoints", `{"id":"`+f.ID+`"}`, true); strings.Contains(s, "private-marker") || !strings.Contains(s, f.ID) {
		t.Fatal("pause missing or secrets leaked")
	}
	args := `{"id":"` + f.ID + `","phase":"request","action":"resume","edit":{"request":`
	call("resolve_breakpoint", args+`{"url":"https://other.test/"}}}`, false)
	call("resolve_breakpoint", args+`{"method":"HEAD"}}}`, true)
	select {
	case abort := <-done:
		if abort || f.Request.Method != "HEAD" {
			t.Fatal("breakpoint edit not applied")
		}
	case <-time.After(2 * time.Second):
		t.Fatal("still paused")
	}
	call("delete_breakpoint", `{"id":"`+id+`"}`, true)
	grant()
	list()
	call("save_breakpoint", `{"url":"*","onRequest":true}`, false)
	mode := func(m string) {
		var res struct {
			Data struct{ Mode, Revision string }
		}
		if json.Unmarshal([]byte(api("POST", path, raw(map[string]string{"revision": revision, "mode": m}), 200)), &res) != nil || res.Data.Mode != m {
			t.Fatal("mode", m)
		}
		revision = res.Data.Revision
	}
	mode("ask")
	list(all...)
	call("get_status", "{}", true)
	call("manage_archive", `{"action":"status"}`, true)
	for _, decision := range []string{"reject", "allow", "revoke"} {
		done := make(chan mcpResult, 1)
		go func() {
			done <- rpc("tools/call", map[string]any{"name": "manage_archive", "arguments": map[string]any{"action": "enable", "enabled": false}})
		}()
		var pending struct {
			Data struct {
				Request struct{ ID, Tool, Details string }
			}
		}
		for range 100 {
			json.Unmarshal([]byte(api("GET", "/flowlens/mcp/pending", "", 200)), &pending)
			if pending.Data.Request.ID != "" {
				break
			}
			time.Sleep(10 * time.Millisecond)
		}
		p := pending.Data.Request
		if p.Tool != "manage_archive" || !strings.Contains(p.Details, "enable") {
			t.Fatal("no approval", p)
		}
		body := raw(map[string]any{"id": p.ID, "allow": decision == "allow"})
		if decision == "revoke" {
			mode("read")
		} else {
			api("POST", "/flowlens/mcp/decision", body, 200)
		}
		api("POST", "/flowlens/mcp/decision", body, 400)
		select {
		case result := <-done:
			if (len(result.Error) == 0 && !result.Result.IsError) != (decision == "allow") {
				t.Fatal("unexpected decision", decision)
			}
		case <-time.After(2 * time.Second):
			t.Fatal("blocked tool")
		}
	}
	mode("full")
	list(all...)
	call("manage_archive", `{"action":"enable","enabled":false}`, true)
	history := api("GET", "/flowlens/mcp/history", "", 200)
	for _, word := range []string{"已允许", "已拒绝", "已撤销", "manage_archive"} {
		if !strings.Contains(history, word) {
			t.Fatal("missing audit", word)
		}
	}
	if strings.Contains(history, key) || strings.Contains(history, "mcp-loopback-result") {
		t.Fatal("sensitive history")
	}
	mode("read")
	list()
	grant("sessions")
}

func TestMCPHistoryBoundAndPrivacy(t *testing.T) {
	r := newMCPRecord("ask", "send_request", []byte(`{"url":"https://user:secret@example.org/path?key=secret#secret","headers":{"Cookie":"secret"},"body":"secret","method":"POST"}`))
	if strings.Contains(r.Details, "secret") || !strings.Contains(r.Details, "https://example.org/path") || !r.Write {
		t.Fatal(r)
	}
	var c mcpCalls
	for i := 0; i < 301; i++ {
		r.Started = int64(i)
		c.finish(r, nil, nil)
	}
	if len(c.history) != 300 || c.history[0].Started != 1 {
		t.Fatal("history limit")
	}
}
