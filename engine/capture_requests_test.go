//go:build windows

package engine

import (
	"bytes"
	"context"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestRequestBookLocalOnly(t *testing.T) {
	e := &Engine{home: t.TempDir()}
	if err := e.writeRouting(captureSettingsFile, []byte(`{"archive":false,"projects":[{"name":"旧方案","filter":{}}]}`)); err != nil {
		t.Fatal(err)
	}
	start := func(e *Engine) func() {
		ctx, cancel := context.WithCancel(t.Context())
		e.startCaptureWorkspace(ctx)
		return func() { cancel(); e.stopCaptureWorkspace() }
	}
	stop := start(e)
	defer stop()
	old := e.captureWorkspace.settings
	if len(old.Projects) != 1 || len(old.Book.Requests) != 0 {
		t.Fatal("legacy settings lost")
	}
	call := func(q workspaceRequest) requestBook {
		t.Helper()
		result, err := e.workspaceCommand(q)
		if err != nil {
			t.Fatal(err)
		}
		return result.(requestBook)
	}
	env := requestEnvironment{Name: "测试", BaseURL: "http://127.0.0.1:8888/", Version: "v2", Locale: "zh-CN", Page: "2", PageSize: "10"}
	envID := call(workspaceRequest{Action: "env-save", Environment: &env}).Environments[0].ID
	r := requestTemplate{Name: "列表", Group: "库存", Method: "GET", URL: "{{baseUrl}}/{{version}}/inventory?page={{page}}&size={{pageSize}}&lang={{locale}}"}
	id := call(workspaceRequest{Action: "request-save", Template: &r}).Requests[0].ID
	if _, err := e.workspaceCommand(workspaceRequest{Action: "request-preview", ID: id}); err == nil {
		t.Fatal("undefined environment accepted")
	}
	preview, err := e.workspaceCommand(workspaceRequest{Action: "request-preview", ID: id, EnvironmentID: envID})
	if err != nil || preview.(map[string]string)["url"] != "http://127.0.0.1:8888/v2/inventory?page=2&size=10&lang=zh-CN" {
		t.Fatal("preview did not expand typed variables")
	}
	raw, err := os.ReadFile(filepath.Join(e.home, captureSettingsFile))
	if err != nil || !bytes.HasPrefix(raw, []byte(localHeader)) || bytes.Contains(raw, []byte("inventory")) {
		t.Fatal("collection was not encrypted")
	}
	restored := &Engine{home: e.home}
	stop2 := start(restored)
	defer stop2()
	b := restored.captureWorkspace.settings
	if b.Archive || b.Projects[0].Name != "旧方案" || b.Book.Requests[0].ID != id || b.Book.Environments[0].ID != envID {
		t.Fatal("book did not round-trip")
	}
	for _, text := range []string{
		`{"action":"request-save","template":{"name":"x","headers":{"Cookie":"private"}}}`,
		`{"action":"request-save","template":{"name":"x","body":"private"}}`,
		`{"action":"env-save","environment":{"token":"private"}}`,
	} {
		rr := httptest.NewRecorder()
		e.dispatch(rr, httptest.NewRequest("POST", "/flowlens/workspace", strings.NewReader(text)), false)
		if rr.Code < 400 || strings.Contains(rr.Body.String(), "private") {
			t.Fatal("unknown field stored or echoed")
		}
	}
	for _, action := range []string{"collections", "request-preview", "request-save", "env-save", "env-delete", "request-delete"} {
		rr := httptest.NewRecorder()
		e.dispatch(rr, httptest.NewRequest("POST", "/flowlens/workspace", strings.NewReader(`{"action":"`+action+`"}`)), true)
		if rr.Code != 403 {
			t.Fatal("remote collection access")
		}
	}
	if _, err := e.workspaceCommand(workspaceRequest{Action: "request-save", Template: &r}); err == nil {
		t.Fatal("duplicate name silently overwrote template")
	}
	env.Name = "本机"
	if got := call(workspaceRequest{Action: "env-save", EnvironmentID: envID, Environment: &env}); len(got.Environments) != 1 || got.Environments[0].Name != "本机" {
		t.Fatal("edit env")
	}
	r.Group = "测试组"
	if got := call(workspaceRequest{Action: "request-save", ID: id, Template: &r}); len(got.Requests) != 1 || got.Requests[0].Group != "测试组" {
		t.Fatal("edit request")
	}
	call(workspaceRequest{Action: "env-delete", EnvironmentID: envID})
	if _, err := e.workspaceCommand(workspaceRequest{Action: "request-preview", ID: id, EnvironmentID: envID}); err == nil {
		t.Fatal("stale environment")
	}
	got := call(workspaceRequest{Action: "request-delete", ID: id})
	if len(got.Requests)+len(got.Environments) != 0 {
		t.Fatal("delete failed")
	}
}

func TestRequestBookRejectsSecrets(t *testing.T) {
	r := requestTemplate{Name: "读取", Group: "本地", Method: "GET", URL: "https://fixture.invalid/status"}
	if u, err := r.expand(nil); err != nil || u != r.URL {
		t.Fatal("static URL")
	}
	for _, url := range []string{
		"https://user:private@fixture.invalid/", "https://fixture.invalid/?password=private", "https://fixture.invalid/?page=private",
		"https://fixture.invalid/?page=1&auth=private", "https://fixture.invalid/?page=1&page=2", "https://fixture.invalid/#private",
		"https://fixture.invalid/token/private", "https://fixture.invalid/%74oken/private", "https://fixture.invalid/01234567890123456789",
		"{{baseUrl}}.evil.invalid/test", "{{baseUrl}}//bad", "{{baseUrl}}/../status", "{{baseUrl}}/{{secret}}", "file:///anything",
		"https://fixture.invalid/\r\nX-Private: private", "https://fixture.invalid/?lang={{token}}",
	} {
		r.URL = url
		if err := checkRequestTemplate(r); err == nil || strings.Contains(err.Error(), "private") {
			t.Errorf("unsafe template accepted or echoed: %q", url)
		}
	}
	env := requestEnvironment{Name: "测试", BaseURL: "https://fixture.invalid", Version: "v1", Locale: "en", Page: "1", PageSize: "20"}
	for _, mutate := range []func(*requestEnvironment){
		func(x *requestEnvironment) { x.Page = "1&key=private" }, func(x *requestEnvironment) { x.Locale = "zh?secret" }, func(x *requestEnvironment) { x.Version = "v2/evil" },
		func(x *requestEnvironment) { x.BaseURL = "https://secret@fixture.invalid" }, func(x *requestEnvironment) { x.Name = "api_key" }, func(x *requestEnvironment) { x.BaseURL = "https://fixture.invalid/path" },
	} {
		tmp := env
		mutate(&tmp)
		if tmp.validate() == nil {
			t.Fatal("unsafe environment")
		}
	}
}
