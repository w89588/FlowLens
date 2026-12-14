package engine

import (
	"encoding/json"
	"fmt"
	"net/netip"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

func TestDashboardCatalogAndLocalOnlySnapshot(t *testing.T) {
	names := config.GetProxyNameList()
	defer config.SetProxyNameList(names)
	cfg, err := compileProfile(Profile{YAML: `proxies:
  - {name: 'Node-01', type: http, server: 192.0.2.8, port: 3128, password: hidden-value}
proxy-providers:
  More:
    type: inline
    payload:
      - {name: 'Node-02', type: http, server: 192.0.2.9, port: 3128}
  Online: {type: http, url: 'https://example.invalid/never?token=hidden-value'}
proxy-groups:
  - {name: First, type: select, proxies: [Node-01, DIRECT]}
  - {name: Second, type: select, use: [More]}
  - {name: Third, type: select, proxies: [DIRECT]}
  - {name: Fourth, type: select, proxies: [DIRECT]}
  - {name: Fifth, type: select, proxies: [DIRECT]}
rules: ["DOMAIN,local.test,First", "MATCH,Second"]
`})
	if err != nil {
		t.Fatal(err)
	}
	defer closeProviders(cfg)
	e := &Engine{home: t.TempDir(), liveConfig: cfg, library: newLibrary()}
	e.library.Entries[0].Name = "本地配置"
	e.dashboard.started = time.Now().Add(-125 * time.Second)
	e.dashboard.expires = time.Now().Add(time.Minute)
	e.dashboard.rss = 12345678
	e.health.link.last = linkObservation{known: true, preferredIPv4: "192.168.2.8"}
	e.listener = &mockMixedListener{address: "0.0.0.0:17891"}
	e.proxyPort.Store(17891)
	v := e.dashboardSnapshot()
	if v.Uptime < 125 || v.Uptime > 130 || v.NodeCount != 2 || v.GroupCount != 5 || v.RuleCount != 2 || len(v.Groups) != 4 || v.Profile != "本地配置" || v.Groups[0] != (dashboardGroup{"First", "Node-01", "Selector"}) || v.Groups[1].Now != "Node-02" || v.Groups[3].Name != "Fourth" || v.LANIP != "192.168.2.8" || v.Memory != 12345678 {
		t.Fatalf("wrong dashboard summary %+v", v)
	}
	index := e.dashboard.catalog
	selection := cfg.Proxies["First"].Adapter().(interface{ Set(string) error })
	if err := selection.Set("DIRECT"); err != nil {
		t.Fatal(err)
	}
	next := e.dashboardSnapshot()
	if next.Groups[0].Now != "DIRECT" || e.dashboard.catalog != index || cfg.Providers["Online"].Count() != 0 {
		t.Fatal("poll was stale, rebuilt the index or initialized an offline provider")
	}
	status := localDashboardCall(t, e, "/flowlens/status", "GET", "", false, 200)
	if status["lan"] != true || status["preferredLan"] != false {
		t.Fatal("bound and preferred LAN were confused")
	}
	wire := localDashboardCall(t, e, "/flowlens/dashboard", "GET", "", false, 200)
	if _, ok := wire["recent"].([]any); !ok {
		t.Fatal("empty recent must be an array")
	}
	body, _ := json.Marshal(wire)
	if strings.Contains(string(body), "hidden-value") || strings.Contains(string(body), "example.invalid") || strings.Contains(string(body), "192.0.2.8") {
		t.Fatal("raw metadata leaked")
	}
	e.listener = nil
	if e.dashboardSnapshot().Uptime != 0 {
		t.Fatal("stopped proxy has uptime")
	}
}

func TestDashboardBoundedRecent(t *testing.T) {
	now := time.Now()
	h := networkHealth{sampleTime: now}
	for i := 0; i < 8; i++ {
		info := &statistic.TrackerInfo{
			Metadata: &C.Metadata{Type: C.HTTP, ProcessPath: `C:\private\app.exe`, Host: fmt.Sprintf("site-%d.test", i)},
			Chain:    C.Chain{"Node", "Primary"}, Start: now.Add(time.Duration(i) * time.Second),
			Rule: "DomainSuffix", RulePayload: "hidden-value",
		}
		if i == 7 {
			info.Metadata.Type, info.Metadata.NetWork = C.TUN, C.UDP
			info.Metadata.Host = "https://user:hidden-value@example.test/path"
			info.Metadata.DstIP = netip.MustParseAddr("192.0.2.1")
			info.Chain = append(info.Chain, "user:hidden-value@node", "https://host.invalid/key?token=hidden-value")
		}
		info.DownloadTotal.Add(int64(i))
		h.join(fmt.Sprint(i), info)
		info.UploadTotal.Add(3)
	}
	h.join("inner", &statistic.TrackerInfo{Metadata: &C.Metadata{Type: C.INNER, Process: "FlowLens", Host: "hidden-value"}})
	active, rows := h.dashboardConnections()
	if len(rows) < 2 || rows[0].Inbound != "TUN" || rows[0].Network != "UDP" || rows[1].Inbound != "HTTP" {
		t.Fatalf("wrong inbound or transport: %+v", rows)
	}
	if active != 8 || len(rows) != 6 || rows[0].Time != now.Add(7*time.Second).UnixMilli() || rows[0].Bytes != 10 || rows[1].Host != "site-6.test" || rows[5].Host != "site-2.test" || rows[0].Process != "app.exe" || rows[1].Rule != "DomainSuffix" || !slices.Equal(rows[1].Chain, []string{"Node", "Primary"}) {
		t.Fatalf("invalid projection: %+v", rows)
	}
	wire, _ := json.Marshal(rows)
	if strings.Contains(string(wire), "private") || strings.Contains(string(wire), "hidden-value") {
		t.Fatal("sensitive connection details leaked")
	}
	h.sample(now.Add(10*time.Second), func(string) bool { return false })
	h.sample(now.Add(11*time.Second), func(string) bool { return false })
	if n, closed := h.dashboardConnections(); n != 0 || !reflect.DeepEqual(closed, rows) {
		t.Fatal("lost a short connection")
	}
	for _, slot := range h.recent {
		if slot.info != nil {
			t.Fatal("retained full metadata after close")
		}
	}
	h.clearRecent()
	if _, rows := h.dashboardConnections(); len(rows) != 0 {
		t.Fatal("clear left recent connections")
	}
}

func TestDashboardPreferredLAN(t *testing.T) {
	adapters := map[uint32]linkAdapter{
		1: {index: 1, metric4: 10, privateIPv4: "192.168.1.2"},
		2: {index: 2, metric4: 2, privateIPv4: "10.0.0.5"},
		3: {index: 3, tunnel: true, metric4: 1, privateIPv4: "10.0.1.6"},
	}
	observed := selectLink(adapters, []linkRoute{{index: 1, metric: 6}, {index: 2, metric: 2}, {index: 3}}, false)
	if observed.preferredIPv4 != "10.0.0.5" {
		t.Fatal("ignored default route metric or selected a VPN")
	}
}

func BenchmarkDashboardSnapshot(b *testing.B) {
	e := &Engine{library: newLibrary()}
	e.health.link.last = linkObservation{known: true, preferredIPv4: "192.168.2.8"}
	e.dashboard.expires = time.Now().Add(time.Hour)
	for i := 0; i < 16000; i++ {
		e.health.join(fmt.Sprint(i), &statistic.TrackerInfo{Metadata: &C.Metadata{Type: C.HTTP, Process: "app.exe", Host: "example.test"}, Chain: C.Chain{"Node", "Group"}, Start: time.Now()})
	}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		_, _ = json.Marshal(e.dashboardSnapshot())
	}
}
