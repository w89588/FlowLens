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
)

func TestLibraryFileImport(t *testing.T) {
	old := Profile{YAML: DefaultProfile, URL: "https://example.invalid/lib-private", Auto: true, Overrides: map[string]any{"ipv6": false}}
	e := &Engine{home: t.TempDir(), profile: old, library: newLibrary()}
	path := filepath.Join(e.home, "routing.json")
	active, revision := e.library.Active, e.library.Revision
	r := libraryRequest{Action: "file-check", Name: "本机中文配置", Format: "yaml", YAML: "\ufeff" + libYAML}
	summary := testLibCall(t, e, r, false, nil)
	if summary["nodes"] != 1 || summary["groups"] != 0 || summary["rules"] != 1 || summary["providers"] != 0 || summary["mode"] != "rule" || len(summary) != 5 {
		t.Fatalf("unexpected preview: %#v", summary)
	}
	if _, err := os.Stat(path); !errors.Is(err, os.ErrNotExist) || e.library.Revision != revision || len(e.library.Entries) != 1 {
		t.Fatal("preview mutated library")
	}
	r.Action = "create"
	out := testLibCall(t, e, r, false, nil)
	if out["applied"] != false || out["active"] != active || !sameValue(old, e.profile) || e.library.Revision == revision {
		t.Fatal("creating a profile should never switch or change the active configuration")
	}
	added := e.library.find(str(out["createdID"]))
	if added == nil || added.Name != r.Name || added.Saved == nil || !sameValue(*added.Saved, Profile{YAML: libYAML}) {
		t.Fatal("unexpected imported entry, BOM, subscription or inherited credentials")
	}
	raw, err := os.ReadFile(path)
	if err != nil || !bytes.HasPrefix(raw, []byte(localHeader)) || bytes.Contains(raw, []byte("lib-private")) {
		t.Fatal("file not stored in encrypted library")
	}
	r.Revision = revision
	if _, err = e.libraryCommand(t.Context(), r, nil); !errors.Is(err, staleLibrary) {
		t.Fatal("stale revision accepted")
	}
	testLibCall(t, e, r, true, nil) // duplicate name
	r.Format = "json"
	r.YAML = `{"mode":"direct","proxies":[],"rules":["MATCH,DIRECT"]}`
	r.Name = "等效 JSON"
	r.Action = "file-check"
	if testLibCall(t, e, r, false, nil)["mode"] != "direct" {
		t.Fatal("JSON mode lost")
	}
	r.Action = "create"
	out = testLibCall(t, e, r, false, nil)
	if len(e.library.Entries) != 3 || e.library.find(str(out["createdID"])).Saved.YAML != r.YAML || out["active"] != active {
		t.Fatal("JSON import modified source or active entry")
	}
	reopened := &Engine{home: e.home}
	loaded, err := reopened.loadRouting()
	if err != nil || !sameValue(old, loaded) || reopened.library.Active != active || len(reopened.library.Entries) != 3 {
		t.Fatal("encrypted library did not survive reopening", err)
	}
}

func TestLibraryFileTransportBoundary(t *testing.T) {
	e := &Engine{home: t.TempDir(), profile: Profile{YAML: DefaultProfile}, library: newLibrary()}
	command := map[string]string{
		"action": "file-check", "revision": e.library.Revision, "format": "yaml",
		"yaml": libYAML, "path": "private.yaml",
	}
	post := func() *httptest.ResponseRecorder {
		t.Helper()
		b, err := json.Marshal(command)
		if err != nil {
			t.Fatal(err)
		}
		rr := httptest.NewRecorder()
		e.dispatch(rr, httptest.NewRequest("POST", "/flowlens/library", bytes.NewReader(b)), false)
		return rr
	}
	if rr := post(); rr.Code != 400 || strings.Contains(rr.Body.String(), "private.yaml") {
		t.Fatal("path fields must be rejected without disclosure")
	}
	delete(command, "path")
	// Even a file padded to exactly 8 MiB with doubly escaped characters
	// must fit the 20 MiB request cap and return only the summary.
	command["yaml"] = libYAML + "#" + strings.Repeat("\"", profileFileLimit-len(libYAML)-1)
	if rr := post(); rr.Code != 200 || rr.Body.Len() > 512 || !strings.Contains(rr.Body.String(), "\"nodes\":1") || strings.Contains(rr.Body.String(), "lib-private") {
		t.Fatalf("unexpected full-size import preview, status %d", rr.Code)
	}
}

func TestLibraryFileRejectsInvalidWithoutWrite(t *testing.T) {
	e := &Engine{home: t.TempDir(), profile: Profile{YAML: DefaultProfile}, library: newLibrary()}
	original := e.copyLibrary()
	noFetch := func(context.Context, string) (downloadedProfile, error) {
		t.Fatal("file import tried to fetch a subscription")
		return downloadedProfile{}, nil
	}
	for _, v := range []libraryRequest{
		{Format: "json", YAML: libYAML},
		{Format: "json", YAML: `{"rules":[],"token":"lib-private",}`},
		{Format: "yaml", YAML: "rules: []\n---\nproxies: []\n"},
		{Format: "yaml", YAML: "\ufeff \r\n"},
		{Format: "yaml", YAML: "rules: []\n\xff"},
		{Format: "yaml", YAML: "rules: []\n\x00"},
		{Format: "yaml", YAML: strings.Repeat("x", profileFileLimit+1)},
		{Format: "yaml", YAML: "proxies: [lib-private\n"},
		{Format: "yaml", YAML: "rules: []\nrules: [lib-private]\n"},
		{Format: "yaml", YAML: "- lib-private"},
		{Format: "yaml", YAML: "https://fake.test/lib-private"},
		{Format: "yaml", YAML: "not-a-profile: lib-private"},
		{Format: "yaml", YAML: libYAML, URL: "https://fake.test/lib-private"},
		{Format: "yaml", YAML: libYAML, Auto: true},
		{Format: "text", YAML: libYAML},
	} {
		for _, a := range []string{"file-check", "create"} {
			v.Action, v.Revision, v.Name = a, original.Revision, "错误文件"
			_, err := e.libraryCommand(t.Context(), v, noFetch)
			if err == nil || strings.Contains(err.Error(), "lib-private") || strings.Contains(err.Error(), "fake.test") {
				t.Fatalf("%s accepted invalid %s with %d bytes or returned sensitive data", a, v.Format, len(v.YAML))
			}
		}
	}
	r := libraryRequest{Action: "create", Revision: original.Revision, Name: "无效规则", Format: "yaml", YAML: strings.Replace(libYAML, "MATCH,DIRECT", "MATCH,lib-private", 1)}
	b, _ := json.Marshal(r)
	for _, remote := range []bool{true, false} {
		rr := httptest.NewRecorder()
		e.dispatch(rr, httptest.NewRequest("POST", "/flowlens/library", bytes.NewReader(b)), remote)
		if remote && rr.Code != 403 || !remote && rr.Code != 400 || strings.Contains(rr.Body.String(), "lib-private") || strings.Contains(rr.Body.String(), "fake.test") {
			t.Fatalf("unexpected response to invalid import (remote=%t, status=%d)", remote, rr.Code)
		}
	}
	r.YAML = libYAML
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := e.libraryCommand(ctx, r, noFetch); err == nil {
		t.Fatal("cancelled save succeeded")
	}
	if _, err := os.Stat(filepath.Join(e.home, "routing.json")); !errors.Is(err, os.ErrNotExist) || !sameValue(e.library, original) || e.profile.YAML != DefaultProfile {
		t.Fatal("rejected import changed state")
	}
}
