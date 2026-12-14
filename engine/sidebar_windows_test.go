package engine

import (
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestSidebarLocalPreferences(t *testing.T) {
	e := &Engine{home: t.TempDir(), library: newLibrary()}
	assertState := func(data map[string]any, main, capture bool) {
		t.Helper()
		if data["sidebarCollapsed"] != main || data["captureSidebarCollapsed"] != capture {
			t.Fatalf("unexpected sidebars: main=%v capture=%v", data["sidebarCollapsed"], data["captureSidebarCollapsed"])
		}
	}
	status := func() map[string]any {
		return localDashboardCall(t, e, "/flowlens/status", "GET", "", false, 200)
	}
	assertState(status(), false, false)
	const setMain = `{"window":"main","collapsed":true}`
	const setCapture = `{"window":"capture","collapsed":true}`
	for _, method := range []string{"GET", "POST"} {
		localDashboardCall(t, e, "/flowlens/sidebar", method, setCapture, true, 403)
	}
	localDashboardCall(t, e, "/flowlens/sidebar", "GET", "", false, 405)
	for _, invalid := range []string{
		"{}", `{"collapsed":true}`, `{"window":"main"}`, `{"window":"capture","collapsed":null}`,
		`{"window":"../lan","collapsed":true}`, `{"window":"main","collapsed":"true"}`,
		`{"window":"main","collapsed":false,"capture":true}`, setMain + "{}",
	} {
		localDashboardCall(t, e, "/flowlens/sidebar", "POST", invalid, false, 400)
	}
	assertState(status(), false, false)
	if files, err := os.ReadDir(e.home); err != nil || len(files) != 0 {
		t.Fatal("rejected requests created files", files, err)
	}
	post := func(body string) map[string]any {
		return localDashboardCall(t, e, "/flowlens/sidebar", "POST", body, false, 200)
	}
	assertState(post(setMain), true, false)
	assertState(post(setCapture), true, true)
	assertState(post(`{"window":"main","collapsed":false}`), false, true)
	e = &Engine{home: e.home, library: newLibrary(), sidebar: readSidebar(e.home)}
	assertState(status(), false, true)
	remote := localDashboardCall(t, e, "/flowlens/status", "GET", "", true, 200)
	for _, key := range []string{"sidebarCollapsed", "captureSidebarCollapsed"} {
		if _, ok := remote[key]; ok {
			t.Fatalf("remote status exposed %s", key)
		}
	}
}

func TestSidebarIndependentWrites(t *testing.T) {
	e := &Engine{home: t.TempDir()}
	start := make(chan struct{})
	done := make(chan int, 2)
	for _, window := range []string{"main", "capture"} {
		go func() {
			<-start
			for _, value := range []string{"true", "false", "true"} {
				body := `{"window":"` + window + `","collapsed":` + value + `}`
				w := httptest.NewRecorder()
				e.dispatch(w, httptest.NewRequest("POST", "/flowlens/sidebar", strings.NewReader(body)), false)
				if w.Code != 200 {
					done <- w.Code
					return
				}
			}
			done <- 200
		}()
	}
	close(start)
	a, b := <-done, <-done
	want := sidebarPrefs{Main: true, Capture: true}
	if a != 200 || b != 200 || e.sidebar != want || readSidebar(e.home) != want {
		t.Fatal("a concurrent sidebar change was lost", a, b, e.sidebar)
	}
	if err := os.WriteFile(filepath.Join(e.home, captureSidebarFile), []byte("bad data"), 0600); err != nil {
		t.Fatal(err)
	}
	if got := readSidebar(e.home); !got.Main || got.Capture {
		t.Fatal("invalid capture setting affected main", got)
	}
}

func TestSidebarSaveFailurePreservesState(t *testing.T) {
	e := &Engine{home: t.TempDir()}
	if err := os.Mkdir(filepath.Join(e.home, mainSidebarFile), 0700); err != nil {
		t.Fatal(err)
	}
	localDashboardCall(t, e, "/flowlens/sidebar", "POST", `{"window":"capture","collapsed":true}`, false, 200)
	localDashboardCall(t, e, "/flowlens/sidebar", "POST", `{"window":"main","collapsed":true}`, false, 400)
	if e.sidebar.Main || !e.sidebar.Capture || e.sidebar != readSidebar(e.home) {
		t.Fatal("failed save changed in-memory preference or the other window")
	}
}
