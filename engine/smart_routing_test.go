package engine

import (
	"context"
	"encoding/json"
	"github.com/metacubex/mihomo/common/utils"
	C "github.com/metacubex/mihomo/constant"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type smartMockNode struct {
	C.Proxy
	name        string
	history     []C.DelayHistory
	unavailable bool
	called      func(context.Context, string)
}

func (p *smartMockNode) Name() string        { return p.name }
func (p *smartMockNode) Type() C.AdapterType { return C.Trojan }
func (p *smartMockNode) DelayHistoryForTestUrl(url string) []C.DelayHistory {
	if url != smartURL {
		panic("unexpected URL")
	}
	return p.history
}
func (p *smartMockNode) AliveForTestUrl(url string) bool { return !p.unavailable }
func (p *smartMockNode) URLTest(ctx context.Context, url string, expected utils.IntRanges[uint16]) (uint16, error) {
	if !expected.Check(204) || expected.Check(200) {
		panic("expected 204 only")
	}
	p.called(ctx, url)
	return 33, nil
}
func (p *smartMockNode) samples(now time.Time, ds ...uint16) {
	p.history = nil
	for i, d := range ds {
		p.history = append(p.history, C.DelayHistory{Time: now.Add(-time.Duration(len(ds)-1-i) * time.Minute), Delay: d})
	}
}

type smartMockGroup struct {
	topologyFixture
	changes int
}

func (g *smartMockGroup) Adapter() C.ProxyAdapter { return g }
func (g *smartMockGroup) Set(name string) error   { g.changes++; g.selected = name; return nil }

func smartFixture(now time.Time) (*smartMockNode, *smartMockNode, *smartMockGroup, smartGroup) {
	a := &smartMockNode{name: "Asia A"}
	b := &smartMockNode{name: "trojan://secret@test.invalid"}
	a.samples(now, 240, 250, 260)
	b.samples(now, 60, 55, 50)
	g := &smartMockGroup{topologyFixture: topologyFixture{label: "池", selected: a.name, kind: C.Selector, members: []C.Proxy{a, b, &topologyFixture{kind: C.Direct, label: "DIRECT"}, &topologyFixture{kind: C.URLTest, label: "自动组"}}}}
	return a, b, g, smartGroups(map[string]C.Proxy{g.label: g})[0]
}

func TestSmartRecommendation(t *testing.T) {
	now := time.Now()
	a, b, _, g := smartFixture(now)
	check := func(want bool) {
		view := smartMembers(g, 0, now)
		view.recommend(nil)
		if len(view.Nodes) != 2 || view.Switch != want {
			t.Fatalf("%#v", view)
		}
		raw, _ := json.Marshal(view)
		if strings.Contains(string(raw), "secret") {
			t.Fatal("name not masked")
		}
	}
	check(true)
	b.unavailable = true
	check(false)
	b.unavailable = false
	b.samples(now, 55, 0, 0, 55, 0)
	check(false)
	b.samples(now.Add(-11*time.Minute), 25, 30)
	check(false)
	b.samples(now, 220, 240)
	check(false)
	b.samples(now, 5, 10, 0, 35)
	stats := smartStats(now, b, 1)
	if stats.Score != 85 || stats.Median != 10 || stats.Failures != 1 || stats.Consecutive != 0 || !stats.Available {
		t.Fatal("wrong failure penalty")
	}
	a.samples(now, 90, 0)
	check(false)
	a.samples(now, 90, 0, 0)
	check(true)
}
func TestSmartAuthorizationAndDebounce(t *testing.T) {
	now := time.Now()
	a, b, group, g := smartFixture(now)
	e := &Engine{lifecycle: t.Context()}
	e.proxyPort.Store(1234)
	state := &e.smart
	table := smartMembers(g, 0, now)
	table.recommend(nil)
	q := smartCommand{Action: "enable", Group: g.ID, Revision: table.Revision, Nodes: []string{smartID(a.name), smartID(b.name)}}
	if e.smartAction(q, g, table, now) == nil {
		t.Fatal("no consent")
	}
	q.Interval = 60
	q.ConfirmSwitch = true
	if e.smartAction(q, g, table, now) == nil {
		t.Fatal("no consent for probing")
	}
	q.Interval = 0
	if err := e.smartAction(q, g, table, now); err != nil {
		t.Fatal(err)
	}
	state.consider(table, now)
	state.consider(table, now.Add(time.Minute))
	if group.changes != 0 {
		t.Fatal("same measurements reused")
	}
	next := now.Add(time.Minute)
	a.samples(next, 250, 260)
	b.samples(next, 35, 35)
	repeated := smartMembers(g, 0, next)
	repeated.recommend(q.Nodes)
	state.consider(repeated, next)
	if group.selected != b.name || e.smartRevision() != 1 || len(e.profile.Selections) > 0 {
		t.Fatal("expected temporary switch")
	}
	a.samples(next, 15, 15)
	b.samples(next, 0, 0)
	fail := smartMembers(g, 0, next)
	fail.recommend(q.Nodes)
	state.consider(fail, next.Add(20*time.Second))
	if state.grant.contender != "" {
		t.Fatal("cooldown bypassed")
	}
	e.smartManual(g.raw)
	if state.grant != nil {
		t.Fatal("manual same-name choice must revoke")
	}
	stale := smartMembers(g, state.epoch, next)
	if e.smartAction(q, g, stale, next) == nil {
		t.Fatal("stale revision accepted")
	}
	q.Revision = stale.Revision
	if err := e.smartAction(q, g, stale, next); err != nil {
		t.Fatal(err)
	}
	group.members[0] = &smartMockNode{name: a.name}
	if state.grant.valid(group) {
		t.Fatal("replacement proxy must require new consent")
	}
	e.smartReset()
	if state.grant != nil {
		t.Fatal("active after reset")
	}
}
func TestSmartManualSwitchAndScope(t *testing.T) {
	now := time.Now()
	a, b, group, g := smartFixture(now)
	e := &Engine{lifecycle: t.Context()}
	table := smartMembers(g, 0, now)
	q := smartCommand{Action: "switch", Group: g.ID, Target: smartID(b.name), Revision: table.Revision, Nodes: []string{smartID(a.name), smartID(b.name)}}
	if e.smartAction(q, g, table, now) == nil {
		t.Fatal("no explicit consent")
	}
	q.ConfirmSwitch = true
	q.Nodes[1] = "bad"
	if e.smartAction(q, g, table, now) == nil {
		t.Fatal("invalid scope accepted")
	}
	q.Nodes[1] = smartID(b.name)
	if err := e.smartAction(q, g, table, now); err != nil || group.selected != b.name || e.smartRevision() != 1 {
		t.Fatalf("switch failed %v", err)
	}
}
func TestSmartOfflineProbe(t *testing.T) {
	var calls, inflight, peak atomic.Int32
	nodes := []C.Proxy{}
	for i := 0; i < 8; i++ {
		nodes = append(nodes, &smartMockNode{called: func(ctx context.Context, url string) {
			if url != "https://www.gstatic.com/generate_204" {
				t.Error("unexpected URL")
			}
			if _, ok := ctx.Deadline(); !ok {
				t.Error("missing timeout")
			}
			calls.Add(1)
			n := inflight.Add(1)
			if n > peak.Load() {
				peak.Store(n)
			}
			time.Sleep(time.Millisecond)
			inflight.Add(-1)
		}})
	}
	smartProbe(t.Context(), nodes)
	if peak.Load() > 2 || calls.Load() != 8 {
		t.Fatal("incorrect probe limits")
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	smartProbe(ctx, nodes)
	if calls.Load() != 8 {
		t.Fatal("probe after cancel")
	}
	e := &Engine{lifecycle: t.Context()}
	now := time.Now()
	a, b, _, g := smartFixture(now)
	a.called = func(ctx context.Context, _ string) { <-ctx.Done() }
	b.called = a.called
	table := smartMembers(g, 0, now)
	q := smartCommand{Action: "probe", Group: g.ID, Revision: table.Revision, Nodes: []string{smartID(a.name), smartID(b.name)}}
	if e.smartAction(q, g, table, now) == nil {
		t.Fatal("silent probing")
	}
	q.ConfirmProbe = true
	e.mu.Lock()
	err := e.smartAction(q, g, table, now)
	e.smartManual(g.raw)
	// The previous worker's final cleanup is still waiting on e.mu. Even
	// a new revision past the cooldown must not be installed over it.
	newTable := smartMembers(g, e.smart.epoch, now.Add(time.Minute))
	second := q
	second.Revision = newTable.Revision
	overlap := e.smartAction(second, g, newTable, now.Add(time.Minute))
	e.mu.Unlock()
	if overlap == nil {
		t.Fatal("new job started before cancelled probe finished")
	}
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 100; i++ {
		e.mu.Lock()
		done := e.smart.cancel == nil
		e.mu.Unlock()
		if done {
			if e.smartAction(second, g, newTable, now) == nil {
				t.Fatal("probe throttling missing")
			}
			return
		}
		time.Sleep(time.Millisecond)
	}
	t.Fatal("manual override didn't cancel probes")
}
func TestSmartNodeTypes(t *testing.T) {
	now := time.Now()
	_, _, _, g := smartFixture(now)
	for _, kind := range []C.AdapterType{C.Direct, C.Reject, C.RejectDrop, C.Compatible, C.Pass, C.PassRule, C.Rematch, C.Dns, C.Relay, C.Selector, C.URLTest, C.Fallback, C.LoadBalance, C.AdapterType(9999)} {
		g.members = append(g.members, &topologyFixture{label: kind.String(), kind: kind})
	}
	table := smartMembers(g, 0, now)
	if len(table.Nodes) != 2 {
		t.Fatal("non-node member became a candidate")
	}
	for _, kind := range []C.AdapterType{C.Reject, C.URLTest, C.Fallback, C.LoadBalance, C.Relay} {
		manual := smartGroups(map[string]C.Proxy{"测试": &smartMockGroup{topologyFixture: topologyFixture{kind: kind}}})
		if len(manual) != 0 {
			t.Fatal("non-manual group became a selector")
		}
	}
}
func TestSmartLocalOnly(t *testing.T) {
	e := &Engine{}
	for _, tc := range []struct {
		method, body string
		remote       bool
		code         int
	}{
		{"GET", "", true, 403}, {"POST", `{"action":"pause"}`, true, 403}, {"POST", `{"action":"probe","url":"https://test.invalid"}`, false, 400}, {"POST", `{"action":"pause"}`, false, 200}, {"GET", "", false, 200},
	} {
		w := httptest.NewRecorder()
		e.dispatch(w, httptest.NewRequest(tc.method, "/flowlens/smart-routing", strings.NewReader(tc.body)), tc.remote)
		if w.Code != tc.code {
			t.Fatalf("want %d got %d", tc.code, w.Code)
		}
	}
}
