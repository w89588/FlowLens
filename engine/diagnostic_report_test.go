//go:build windows

package engine

import (
	"errors"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestDiagnosticReport(t *testing.T) {
	const marker = "never-export-fixture"
	e := &Engine{token: marker, home: marker, warning: marker, profile: Profile{YAML: marker, URL: marker}}
	e.logAction("/procs/profile/"+marker, errors.New(marker))
	if len(e.collectReport(false).Events) != 0 {
		t.Fatal("unexpected action allowed")
	}
	for range reportLimit + 4 {
		e.logAction("/procs/start", nil)
	}
	e.logAction("workspace/apply", errors.New(marker))
	events := e.collectReport(false).Events
	if len(events) != reportLimit || events[0].Success || events[0].Action != "应用项目或方案" || !events[1].Success {
		t.Fatal("incorrect ring output")
	}
	request := func(method, body string, remote bool, want int) {
		t.Helper()
		rr := httptest.NewRecorder()
		e.dispatch(rr, httptest.NewRequest(method, "/procs/report", strings.NewReader(body)), remote)
		if rr.Code != want || strings.Contains(rr.Body.String(), marker) {
			t.Fatalf("report response %d", rr.Code)
		}
	}
	request("GET", "", false, 200)
	request("GET", "", true, 403)
	request("POST", `{"action":"clear"}`, true, 403)
	request("POST", `{"action":"clear","other":true}`, false, 400)
	if len(e.collectReport(false).Events) != reportLimit {
		t.Fatal("unauthorized clear")
	}
	request("POST", `{"action":"clear"}`, false, 200)
	if len(e.collectReport(false).Events) != 0 {
		t.Fatal("log not cleared")
	}
}
