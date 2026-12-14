//go:build windows

package engine

import (
	"bytes"
	"context"
	"errors"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

func TestDailyTraffic(t *testing.T) {
	s := &trafficInsights{data: statsStore{Enabled: true, Days: map[string]*dailyStats{}}, flows: map[string]*observedFlow{}}
	now := time.Date(2026, 10, 31, 23, 59, 59, 0, time.Local)
	info := &statistic.TrackerInfo{Metadata: &C.Metadata{Process: "SyntheticApp", Host: "ExAmple.Test.", Type: C.HTTP}, Chain: C.Chain{"NodeA", "Selector"}}
	s.join("sample", info)
	info.UploadTotal.Add(2)
	info.DownloadTotal.Add(10)
	s.sample(now)
	info.UploadTotal.Add(7)
	info.DownloadTotal.Add(100)
	s.sample(now.Add(time.Second))
	s.sample(now.Add(2 * time.Second))
	for day, expected := range map[string]volume{"2026-10-31": {2, 10}, "2026-11-01": {7, 100}} {
		d := s.data.Days[day]
		if d == nil || d.Total != expected || d.Apps["SyntheticApp"] != expected || d.Hosts["example.test"] != expected || d.Nodes["NodeA"] != expected || len(d.Nodes) != 1 {
			t.Fatalf("unexpected counters %s %+v", day, d)
		}
	}
	if len(s.flows) != 0 {
		t.Fatal("closed flows retained")
	}
	s.prune(now.AddDate(0, 0, 30))
	if len(s.data.Days) != 1 || s.data.Days["2026-11-01"] == nil {
		t.Fatal("retention should use local calendar days")
	}
	counts := map[string]volume{}
	for _, k := range []string{"a", "b", "c", "a"} {
		addVolume(counts, k, 1, volume{Up: 1})
	}
	if counts["a"].Up != 2 || counts["其他"].Up != 2 {
		t.Fatalf("cardinality cap lost traffic: %v", counts)
	}
}

func TestInsightPersistenceAndAccess(t *testing.T) {
	home := t.TempDir()
	run := func() *Engine {
		e := &Engine{home: home}
		ctx, cancel := context.WithCancel(t.Context())
		e.cancel = cancel
		e.startInsights(ctx)
		return e
	}
	e := run()
	defer func() { e.cancel(); e.stopInsights() }()
	invoke := func(path, body string, remote bool, code int) string {
		t.Helper()
		method := "GET"
		if body != "" {
			method = "POST"
		}
		w := httptest.NewRecorder()
		e.dispatch(w, httptest.NewRequest(method, path, strings.NewReader(body)), remote)
		if w.Code != code {
			t.Fatalf("%d %s", w.Code, w.Body.String())
		}
		return w.Body.String()
	}
	const path = "/flowlens/insights"
	invoke(path, "", true, 403)
	invoke("/flowlens/rule-hits", "", true, 403)
	invoke(path+"?day=tomorrow", "", false, 400)
	invoke(path, `{"action":"enable"}`, false, 400)
	e.insights.probe("SecretNode")(30, nil)
	if len(e.insights.data.Days) != 0 {
		t.Fatal("unexpected default retention")
	}
	invoke(path, `{"action":"enable","confirm":true}`, false, 200)
	e.insights.probe("SecretNode")(130, nil)
	e.insights.probe("SecretNode")(0, errors.New("timeout"))
	e.cancel()
	e.stopInsights()
	blob, err := os.ReadFile(filepath.Join(home, insightFile))
	if err != nil || !bytes.HasPrefix(blob, []byte(localHeader)) || bytes.Contains(blob, []byte("SecretNode")) {
		t.Fatal("unencrypted stats", err)
	}
	e = run()
	got := invoke(path, "", false, 200)
	for _, part := range []string{`"enabled":true`, `"SecretNode"`, `"tests":2`, `"ok":1`, `"millis":130`} {
		if !strings.Contains(got, part) {
			t.Fatalf("missing %q %s", part, got)
		}
	}
	late := e.insights.probe("SecretNode")
	invoke(path, `{"action":"clear","confirm":true}`, false, 200)
	late(12, nil)
	if strings.Contains(invoke(path, "", false, 200), "SecretNode") {
		t.Fatal("late probe restored cleared data")
	}
	invoke(path, `{"action":"disable","confirm":true}`, false, 200)
	e.insights.probe("SecretNode")(1, nil)
	if len(e.insights.data.Days) != 0 {
		t.Fatal("samples after pause")
	}
}

func TestRuleHitMapping(t *testing.T) {
	p := Profile{YAML: DefaultProfile, Overrides: map[string]any{appPolicies: []any{map[string]any{"process": "app.exe", "target": "DIRECT", "capture": false}}}}
	cfg, err := compileProfile(p)
	if err != nil {
		t.Fatal(err)
	}
	e := &Engine{}
	e.bindRuleLabels(cfg, p)
	if len(e.ruleStats.rules) != 1 || len(cfg.Rules) != 2 {
		t.Fatal("wrong application policy offset")
	}
	cfg.Rules[0].Match(&C.Metadata{Process: "app.exe"}, C.RuleMatchHelper{})
	cfg.Rules[1].Match(&C.Metadata{Process: "app.exe"}, C.RuleMatchHelper{})
	cfg.Rules[1].Match(&C.Metadata{Process: "app.exe"}, C.RuleMatchHelper{})
	stats := e.ruleStats.view("a").(map[string]any)
	hits := stats["hits"].(map[int]uint64)
	if len(hits) != 1 || hits[0] != 2 || stats["revision"] != "a" {
		t.Fatalf("application policies mismapped %+v", stats)
	}
}

func TestInsightSettingsPersistenceFailure(t *testing.T) {
	e := &Engine{home: t.TempDir()}
	ctx, cancel := context.WithCancel(t.Context())
	e.startInsights(ctx)
	cancel()
	<-e.insights.done // allow deterministic checks of the retry queue
	defer e.stopInsights()
	path := filepath.Join(e.home, insightFile)
	block := func(fail bool) {
		t.Helper()
		var err error
		if fail {
			err = os.Mkdir(path+".new", 0700)
		} else {
			err = os.Remove(path + ".new")
		}
		if err != nil {
			t.Fatal(err)
		}
	}
	call := func(action string, status int, want string) {
		t.Helper()
		w := httptest.NewRecorder()
		body := strings.NewReader(`{"confirm":true,"action":"` + action + `"}`)
		method := "POST"
		if action == "" {
			method = "GET"
		}
		e.insightsAPI(w, httptest.NewRequest(method, "/flowlens/insights", body))
		if w.Code != status || !strings.Contains(w.Body.String(), want) {
			t.Fatalf("action %s: %d %s", action, w.Code, w.Body.String())
		}
	}
	block(true)
	call("enable", 400, "未开启统计")
	e.insights.probe("ignored")(42, nil)
	call("", 200, `"enabled":false`)
	if e.insights.dirty || len(e.insights.data.Days) != 0 {
		t.Fatal("failed enable collected data or queued a silent retry")
	}
	block(false)
	call("enable", 200, `"enabled":true`)
	e.insights.probe("retained")(15, nil)
	if err := e.flushInsights(); err != nil {
		t.Fatal(err)
	}
	saved, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	block(true)
	call("clear", 400, "原记录已保留")
	call("", 200, "retained")
	late := e.insights.probe("ignored")
	call("disable", 400, "重启后可能恢复")
	late(25, nil)
	e.insights.probe("ignored")(50, nil)
	call("", 200, `"enabled":false`)
	if !e.insights.dirty || e.insights.day(time.Now()).Probes["ignored"].Tests != 0 {
		t.Fatal("failed pause lost retry or continued collection")
	}
	if b, err := os.ReadFile(path); err != nil || !bytes.Equal(saved, b) {
		t.Fatal("failed write changed retained file")
	}
	block(false)
	if err := e.flushInsights(); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	data, err := e.openSettings(b)
	if err != nil || !bytes.Contains(data, []byte(`"enabled":false`)) || !bytes.Contains(data, []byte("retained")) || bytes.Contains(data, []byte("ignored")) {
		t.Fatal("pause retry persisted an incorrect snapshot")
	}
}
