package engine

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestAndroidNoMCP(t *testing.T) {
	e, err := New(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer e.Close()
	call := func(method, path, body string) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(method, "http://"+e.addr+path, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+e.token)
		w := httptest.NewRecorder()
		e.serve(w, req)
		return w
	}
	// Even the local app credential cannot enable a server or issue a token.
	for _, path := range []string{"/mcp", "/flowlens/mcp", "/flowlens/mcp/permissions"} {
		for _, method := range []string{"GET", "POST"} {
			w := call(method, path, `{"enabled":true}`)
			if w.Code != http.StatusNotFound && w.Code != http.StatusBadRequest {
				t.Fatalf("unexpected %s %s status %d", method, path, w.Code)
			}
			if strings.Contains(w.Body.String(), `"token"`) || strings.Contains(w.Body.String(), `"permissions"`) {
				t.Fatalf("MCP fields in %s %s response", method, path)
			}
		}
	}
	w := call("GET", "/flowlens/status", "")
	var result struct{ Data map[string]any }
	if w.Code != http.StatusOK || json.Unmarshal(w.Body.Bytes(), &result) != nil || result.Data["version"] != Version {
		t.Fatal("local app status unavailable")
	}
	for _, key := range []string{"mcp", "mcpWrite"} {
		if _, ok := result.Data[key]; ok {
			t.Fatalf("unexpected status field %s", key)
		}
	}
	if _, ok := result.Data["markRevision"]; !ok || call("POST", "/flowlens/clear", "{}").Code != http.StatusOK {
		t.Fatal("local session management unavailable")
	}
}
