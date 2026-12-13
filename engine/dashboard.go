package engine

import (
	"net"
	"os"
	"runtime"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/metacubex/mihomo/component/memory"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	P "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

type dashboardState struct {
	started time.Time // guarded by Engine.mu, preserved across LAN changes
	catalog *dashboardCatalog
	cacheMu sync.Mutex
	expires time.Time
	rss     uint64
	ip      string
}

type dashboardView struct {
	Uptime        int64                 `json:"uptime"`
	UploadTotal   int64                 `json:"uploadTotal"`
	DownloadTotal int64                 `json:"downloadTotal"`
	Connections   int                   `json:"connections"`
	Profile       string                `json:"profile"`
	NodeCount     int                   `json:"nodeCount"`
	GroupCount    int                   `json:"groupCount"`
	RuleCount     int                   `json:"ruleCount"`
	Groups        []dashboardGroup      `json:"groups"`
	Recent        []dashboardConnection `json:"recent"`
	Memory        uint64                `json:"memory"`
	LANIP         string                `json:"lanIP"`
}

type dashboardGroup struct {
	Name string `json:"name"`
	Now  string `json:"now"`
	Type string `json:"type"`
}

type dashboardConnection struct {
	Host    string   `json:"host"`
	Inbound string   `json:"inbound"`
	Network string   `json:"network"`
	Process string   `json:"process"`
	Rule    string   `json:"rule"`
	Chain   []string `json:"chain"`
	Time    int64    `json:"time"`
	Bytes   int64    `json:"bytes"`
}

type dashboardSlot struct {
	id    string
	info  *statistic.TrackerInfo
	final dashboardConnection
}

// UI names may come from subscriptions. Never render an embedded URL,
// credential, query, filesystem path or an arbitrarily large string.
func dashboardLabel(s string) string {
	if len(s) > 255 || strings.ContainsAny(s, "@/\\?#=&") || strings.IndexFunc(s, unicode.IsControl) >= 0 {
		return "已隐藏"
	}
	return s
}

func dashboardConnectionOf(info *statistic.TrackerInfo) dashboardConnection {
	m := info.Metadata
	host := m.RuleHost()
	if host == "" && m.DstIP.IsValid() {
		host = m.DstIP.String()
	}
	host, _, _ = net.SplitHostPort(diagnosticHost(net.JoinHostPort(host, "1")))
	process := healthApp(m)
	if strings.Contains(m.Process, "://") || strings.Contains(m.ProcessPath, "://") {
		process = "已隐藏"
	}
	r := dashboardConnection{
		Inbound: strings.ToUpper(m.Type.String()), Network: strings.ToUpper(m.NetWork.String()),
		Host: host, Process: dashboardLabel(process), Rule: dashboardLabel(info.Rule),
		Time: info.Start.UnixMilli(), Bytes: info.UploadTotal.Load() + info.DownloadTotal.Load(),
		Chain: make([]string, 0, min(len(info.Chain), 12)),
	}
	for _, s := range info.Chain[:min(len(info.Chain), 12)] {
		r.Chain = append(r.Chain, dashboardLabel(s))
	}
	return r
}

func (h *networkHealth) clearRecent() {
	h.mu.Lock()
	clear(h.recent[:])
	h.nextRecent = 0
	h.mu.Unlock()
}

func (h *networkHealth) dashboardConnections() (int, []dashboardConnection) {
	h.mu.Lock()
	active, next, slots, truncated := h.activeConnections, h.nextRecent, h.recent, h.truncated
	h.mu.Unlock()
	if truncated {
		// On overflow the per-app sampler cannot account for every live
		// tracker. Avoid creating or serializing a full connection snapshot.
		active = 0
		statistic.DefaultManager.Range(func(t statistic.Tracker) bool {
			if m := t.Info().Metadata; m != nil && m.Type != C.INNER {
				active++
			}
			return true
		})
	}
	rows := make([]dashboardConnection, 0, len(slots))
	for i := 0; i < len(slots); i++ {
		slot := slots[(next+len(slots)-i-1)%len(slots)]
		if slot.info != nil {
			rows = append(rows, dashboardConnectionOf(slot.info))
		} else if slot.final.Chain != nil {
			rows = append(rows, slot.final)
		}
	}
	return active, rows
}

// User-defined nodes and groups are indexed only when the applied profile
// changes. Provider cardinality and group selection remain live on every poll.
type dashboardCatalog struct {
	nodes, groups int
	first         []C.Proxy
	sources       []P.ProxyProvider
}

func indexDashboard(cfg *config.Config, order []string) *dashboardCatalog {
	c := &dashboardCatalog{}
	for _, name := range order {
		p := cfg.Proxies[name]
		if p == nil || name == "DIRECT" || name == "REJECT" {
			continue
		}
		if _, ok := p.Adapter().(interface{ Now() string }); ok {
			c.groups++
			if len(c.first) < 4 {
				c.first = append(c.first, p)
			}
		} else {
			c.nodes++
		}
	}
	for _, p := range cfg.Providers {
		if p.VehicleType() != P.Compatible {
			c.sources = append(c.sources, p)
		}
	}
	return c
}

func (e *Engine) dashboardProfile(v *dashboardView, now time.Time) linkObservation {
	e.mu.Lock()
	defer e.mu.Unlock()
	if !e.dashboard.started.IsZero() && e.listener != nil {
		v.Uptime = max(0, int64(now.Sub(e.dashboard.started)/time.Second))
	}
	if x := e.library.find(e.library.Active); x != nil {
		v.Profile = dashboardLabel(x.Name)
	}
	if cfg := e.liveConfig; cfg != nil {
		if e.dashboard.catalog == nil {
			e.dashboard.catalog = indexDashboard(cfg, config.GetProxyNameList())
		}
		c := e.dashboard.catalog
		v.NodeCount, v.GroupCount, v.RuleCount = c.nodes, c.groups, len(cfg.Rules)
		for _, p := range c.sources {
			v.NodeCount += p.Count()
		}
		for _, p := range c.first {
			// Mihomo's Now() reads the current selection with touch=false.
			// No dial, URL test, DNS lookup or provider refresh is requested.
			selected := p.Adapter().(interface{ Now() string }).Now()
			v.Groups = append(v.Groups, dashboardGroup{dashboardLabel(p.Name()), dashboardLabel(selected), p.Type().String()})
		}
	}
	return e.health.link.last
}

func (d *dashboardState) localInfo(now time.Time, link linkObservation) (uint64, string) {
	d.cacheMu.Lock()
	defer d.cacheMu.Unlock()
	if !now.Before(d.expires) {
		d.expires = now.Add(15 * time.Second)
		d.rss, d.ip = 0, ""
		if stat, err := memory.GetMemoryInfo(int32(os.Getpid())); err == nil && stat != nil {
			d.rss = stat.RSS
		}
		if runtime.GOOS != "windows" || !link.known {
			if ips, err := pairAddresses(); err == nil && len(ips) > 0 {
				d.ip = ips[0]
			}
		}
	}
	if runtime.GOOS == "windows" && link.known {
		return d.rss, link.preferredIPv4
	}
	return d.rss, d.ip
}

func (e *Engine) dashboardSnapshot() dashboardView {
	now := time.Now()
	v := dashboardView{Groups: make([]dashboardGroup, 0, 4)}
	link := e.dashboardProfile(&v, now)
	v.Memory, v.LANIP = e.dashboard.localInfo(now, link)
	v.UploadTotal, v.DownloadTotal = statistic.DefaultManager.Total()
	v.Connections, v.Recent = e.health.dashboardConnections()
	return v
}
