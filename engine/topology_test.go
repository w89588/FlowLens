package engine

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

type topologyFixture struct {
	C.Proxy
	label, selected string
	kind            C.AdapterType
	members         []C.Proxy
}

func (p *topologyFixture) Name() string        { return p.label }
func (p *topologyFixture) Type() C.AdapterType { return p.kind }
func (p *topologyFixture) Adapter() C.ProxyAdapter {
	if p.members == nil {
		return nil
	}
	return p
}
func (p *topologyFixture) Now() string        { return p.selected }
func (p *topologyFixture) Proxies() []C.Proxy { return p.members }

func TestTopologyGraphRoutes(t *testing.T) {
	for _, label := range []string{"香港 · test.private.invalid:443", "Tokyo - 192.0.2.33", "[2001:db8::1]:443", "https://user:secret@source.invalid", "token=sample"} {
		if topologyLabel(label, 4) != "已隐藏名称 · 4" {
			t.Fatal("address or secret remained visible")
		}
	}
	if topologyLabel("東京 01", 4) != "東京 01" {
		t.Fatal("ordinary node name was lost")
	}
	a := &topologyFixture{label: "Tokyo 01", kind: C.Trojan}
	b := &topologyFixture{label: "trojan://secret@test.invalid", kind: C.Trojan}
	pool := &topologyFixture{label: "节点池", kind: C.LoadBalance, members: []C.Proxy{a, b}}
	root := &topologyFixture{label: "手动", kind: C.Selector, members: []C.Proxy{pool, a}, selected: a.label}
	proxies := map[string]C.Proxy{root.label: root, pool.label: pool, a.label: a, b.label: b}
	var s topologySnapshot
	ids := s.graph(proxies)
	if s.Selected[ids[root.label]] != ids[a.label] || len(s.Selected) != 1 || !slices.Equal(s.Nodes[ids[pool.label]].Members, []int{ids[a.label], ids[b.label]}) {
		t.Fatal("bad group selection")
	}
	now := time.Unix(100, 0)
	makeInfo := func(uuid byte, exit string, typ C.Type) *statistic.TrackerInfo {
		f := &statistic.TrackerInfo{Metadata: &C.Metadata{Type: typ, Host: "private.example", Process: "sensitive"}, Chain: C.Chain{exit, pool.label, root.label}, RulePayload: "secret.rule", Start: now.Add(-time.Minute)}
		f.UUID[0] = uuid
		f.UploadTotal.Store(640)
		f.DownloadTotal.Store(2048)
		return f
	}
	first, second := makeInfo(1, b.label, C.TUN), makeInfo(2, b.label, C.HTTP)
	inner := makeInfo(3, a.label, C.INNER)
	each := func(yield func(*statistic.TrackerInfo) bool) { yield(first); yield(second); yield(inner) }
	before := s.collect(now, time.Time{}, ids, nil, each)
	if s.Active != 2 || s.Ready || s.Download != 4096 || len(s.Paths) != 1 || !slices.Equal(s.Paths[0].Hops, []int{ids[root.label], ids[pool.label], ids[b.label]}) {
		t.Fatal("actual paths cannot be inferred from current selection")
	}
	data, _ := json.Marshal(s)
	for _, bad := range []string{"sensitive", "secret", "private.example", "test.invalid", "trojan://"} {
		if strings.Contains(string(data), bad) {
			t.Fatal("topology exposed private details")
		}
	}
	first.DownloadTotal.Add(256)
	third := makeInfo(4, a.label, C.TUN)
	third.Start = now.Add(time.Second)
	next := topologySnapshot{}
	next.collect(now.Add(2*time.Second), now, ids, before, func(yield func(*statistic.TrackerInfo) bool) { yield(first); yield(third) })
	if !next.Ready || next.Up != 320 || next.Down != 1152 || next.Active != 2 || len(next.Paths) != 2 || next.Paths[0].Down != 1024 || next.Paths[1].Down != 128 {
		t.Fatalf("incorrect active rates %+v", next)
	}
	expired := topologySnapshot{}
	expired.collect(now.Add(12*time.Second), now, ids, before, each)
	if expired.Ready || expired.Down != 0 {
		t.Fatal("old baseline used after pause")
	}
}

func TestTopologyLimits(t *testing.T) {
	proxies := map[string]C.Proxy{}
	g := &topologyFixture{label: "group", kind: C.Selector}
	proxies[g.label] = g
	for i := 0; i < topologyMaxNodes+205; i++ {
		name := fmt.Sprintf("Tokyo-%06d", i)
		g.selected = name
		p := &topologyFixture{label: name, kind: C.Trojan}
		g.members = append(g.members, p)
		proxies[name] = p
	}
	var s topologySnapshot
	ids := s.graph(proxies)
	if !s.Limited || len(s.Nodes) != topologyMaxNodes+1 || s.Selected[ids[g.label]] == 0 || s.Nodes[ids[g.label]].Count != len(g.members) {
		t.Fatal("a large group must retain the current exit")
	}
	s.collect(time.Now(), time.Time{}, ids, nil, func(yield func(*statistic.TrackerInfo) bool) {
		for i, p := range g.members[:topologyMaxPaths+5] {
			yield(&statistic.TrackerInfo{Metadata: &C.Metadata{}, Chain: C.Chain{p.Name(), g.label}, UUID: [16]byte{byte(i), byte(i >> 8)}})
		}
	})
	if len(s.Paths) != topologyMaxPaths || s.Active != topologyMaxPaths+5 {
		t.Fatal("topology path cap should not reduce totals")
	}
}
func TestTopologyLocalReadOnly(t *testing.T) {
	e := &Engine{}
	request := func(method, path string, remote bool, code int) string {
		w := httptest.NewRecorder()
		e.dispatch(w, httptest.NewRequest(method, path, nil), remote)
		if w.Code != code {
			t.Fatalf("%s status %d", method, w.Code)
		}
		return w.Body.String()
	}
	request(http.MethodGet, "/flowlens/topology", true, 403)
	request(http.MethodPost, "/flowlens/topology", false, 405)
	raw := request(http.MethodGet, "/flowlens/topology", false, 200)
	var first struct{ Data topologySnapshot }
	if json.Unmarshal([]byte(raw), &first) != nil || first.Data.Revision == "" || len(first.Data.Nodes) == 0 {
		t.Fatal("missing topology")
	}
	raw = request(http.MethodGet, "/flowlens/topology?graph="+first.Data.Revision, false, 200)
	var next struct{ Data topologySnapshot }
	if json.Unmarshal([]byte(raw), &next) != nil || next.Data.Nodes != nil || first.Data.At != next.Data.At || first.Data.Revision != next.Data.Revision {
		t.Fatal("incremental refresh or rate limit missing")
	}
}
