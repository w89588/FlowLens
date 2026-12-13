package engine

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"net/http"
	"path"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode"

	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

// The kernel has one process-wide tracker manager. Observe joins so a short
// request that opens and closes between samples is still counted. Counters
// are read atomically, without saving URLs, payloads or executable paths.
var healthOwner atomic.Pointer[networkHealth]

func init() {
	statistic.DefaultRequestNotify = func(t statistic.Tracker) {
		if s := currentInsights.Load(); s != nil {
			s.join(t.ID(), t.Info())
		}
		if h := healthOwner.Load(); h != nil {
			h.join(t.ID(), t.Info())
		}
	}
}

type appCounter struct {
	App      string `json:"app"`
	Up       int64  `json:"up"`
	Down     int64  `json:"down"`
	Upload   int64  `json:"upload"`
	Download int64  `json:"download"`
	Active   int    `json:"active"`
}
type flowCounter struct {
	info     *statistic.TrackerInfo
	app      string
	up, down int64
	missing  bool
}

type networkHealth struct {
	scenes            sceneState
	link              reconnectState // guarded by Engine.mu
	mu                sync.Mutex
	flows             map[string]*flowCounter
	applications      map[string]*appCounter
	since, sampleTime time.Time
	truncated         bool
	probing           bool
	next              time.Time
	nodeGeneration    uint64
	records           map[string][]C.DelayHistory
	recent            [6]dashboardSlot
	nextRecent        int
	activeConnections int
}

func (e *Engine) startNetworkHealth(ctx context.Context) {
	h := &e.health
	h.since = time.Now()
	h.sampleTime = h.since
	healthOwner.Store(h)
	go func() {
		defer healthOwner.CompareAndSwap(h, nil)
		ticker := time.NewTicker(time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case now := <-ticker.C:
				h.sample(now, func(id string) bool { return statistic.DefaultManager.Get(id) != nil })
			}
		}
	}()
}

func healthApp(m *C.Metadata) string {
	if m == nil {
		return "未识别"
	}
	s := m.Process
	if s == "" {
		s = m.ProcessPath
	}
	s = path.Base(strings.ReplaceAll(s, "\\", "/"))
	if s == "" || s == "." || s == "/" || len(s) > 256 || strings.IndexFunc(s, unicode.IsControl) >= 0 {
		if m.Uid != 0 {
			return fmt.Sprintf("UID %d", m.Uid)
		}
		return "未识别"
	}
	return s
}

func (h *networkHealth) join(id string, info *statistic.TrackerInfo) {
	// Mihomo may also create separate, non-accounting trackers for DNS or
	// chained proxy sockets. Their INNER metadata has no originating app.
	if info == nil || info.Metadata != nil && info.Metadata.Type == C.INNER && info.Metadata.Process == "" && info.Metadata.ProcessPath == "" {
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.flows == nil {
		h.flows = make(map[string]*flowCounter)
		h.applications = make(map[string]*appCounter)
	}
	if info.Metadata != nil && info.Metadata.Type != C.INNER {
		h.recent[h.nextRecent] = dashboardSlot{id: id, info: info}
		h.nextRecent = (h.nextRecent + 1) % len(h.recent)
		h.activeConnections++
	}
	if len(h.flows) >= 16384 {
		h.truncated = true
		return
	}
	app := healthApp(info.Metadata)
	if h.applications[app] == nil {
		if len(h.applications) >= 511 {
			app = "其他应用"
		}
		if h.applications[app] == nil {
			h.applications[app] = &appCounter{App: app}
		}
	}
	h.flows[id] = &flowCounter{info: info, app: app}
}

func (h *networkHealth) sample(now time.Time, active func(string) bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	period := now.Sub(h.sampleTime).Seconds()
	if period <= 0 {
		return
	}
	h.sampleTime = now
	h.activeConnections = 0
	for _, a := range h.applications {
		a.Up = 0
		a.Down = 0
		a.Active = 0
	}
	for id, flow := range h.flows {
		a := h.applications[flow.app]
		up, down := flow.info.UploadTotal.Load(), flow.info.DownloadTotal.Load()
		a.Up += max(0, up-flow.up)
		a.Down += max(0, down-flow.down)
		flow.up, flow.down = up, down
		if active(id) {
			a.Active++
			if flow.info.Metadata != nil && flow.info.Metadata.Type != C.INNER {
				h.activeConnections++
			}
			flow.missing = false
		} else if flow.missing {
			delete(h.flows, id)
		} else {
			flow.missing = true
		}
	}
	// Once a tracker has left, keep only its small display summary.
	for i := range h.recent {
		slot := &h.recent[i]
		if slot.info != nil && h.flows[slot.id] == nil && (!h.truncated || !active(slot.id)) {
			*slot = dashboardSlot{final: dashboardConnectionOf(slot.info)}
		}
	}
	for _, a := range h.applications {
		a.Upload += a.Up
		a.Download += a.Down
		a.Up = int64(float64(a.Up)/period + 0.5)
		a.Down = int64(float64(a.Down)/period + 0.5)
	}
}

func (h *networkHealth) appSnapshot() map[string]any {
	h.mu.Lock()
	since, truncated := h.since.UnixMilli(), h.truncated
	apps := make([]appCounter, 0, len(h.applications))
	for _, a := range h.applications {
		apps = append(apps, *a)
	}
	h.mu.Unlock()
	slices.SortFunc(apps, func(a, b appCounter) int {
		if a.Up+a.Down != b.Up+b.Down {
			if a.Up+a.Down > b.Up+b.Down {
				return -1
			}
			return 1
		}
		if a.Upload+a.Download != b.Upload+b.Download {
			if a.Upload+a.Download > b.Upload+b.Download {
				return -1
			}
			return 1
		}
		return strings.Compare(a.App, b.App)
	})
	return map[string]any{"apps": apps, "since": since, "truncated": truncated}
}

type healthNode struct {
	Name    string           `json:"name"`
	Kind    string           `json:"kind"`
	History []C.DelayHistory `json:"history"`
	OK      int              `json:"ok"`
}

func healthEligible(p C.Proxy) bool {
	return p != nil && (p.Type() == C.Direct || p.Type() >= C.Shadowsocks)
}

func mergedDelays(a, b []C.DelayHistory) []C.DelayHistory {
	v := append(slices.Clone(a), b...)
	slices.SortFunc(v, func(x, y C.DelayHistory) int { return x.Time.Compare(y.Time) })
	if len(v) > 20 {
		v = v[len(v)-20:]
	}
	return v
}

// This history belongs to the live proxy objects, unlike the opt-in daily
// aggregates. Names can be reused by unrelated subscriptions or trials.
func (h *networkHealth) resetNodeHistory() {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.nodeGeneration++
	h.records = nil
}

func (h *networkHealth) generation() uint64 {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.nodeGeneration
}

func (h *networkHealth) recordDelay(generation uint64, name string, d C.DelayHistory) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if generation != h.nodeGeneration {
		return
	}
	if h.records == nil {
		h.records = map[string][]C.DelayHistory{}
	}
	if len(h.records) >= 512 && h.records[name] == nil {
		return
	}
	h.records[name] = mergedDelays(h.records[name], []C.DelayHistory{d})
}

func (h *networkHealth) nodes(proxies map[string]C.Proxy) []healthNode {
	h.mu.Lock()
	// recordDelay always replaces its slice. Copy the small map so that
	// reading or sorting a large subscription never blocks tracker joins.
	records := maps.Clone(h.records)
	h.mu.Unlock()
	nodes := make([]healthNode, 0, len(proxies))
	for name, p := range proxies {
		if !healthEligible(p) {
			continue
		}
		n := healthNode{Name: name, Kind: p.Type().String(), History: mergedDelays(p.DelayHistory(), records[name])}
		for _, d := range n.History {
			if d.Delay > 0 {
				n.OK++
			}
		}
		nodes = append(nodes, n)
	}
	slices.SortFunc(nodes, func(a, b healthNode) int { return strings.Compare(a.Name, b.Name) })
	return nodes
}

type entryReport struct {
	Entry        string         `json:"entry"`
	Port         int            `json:"port"`
	Listening    bool           `json:"listening"`
	LAN          bool           `json:"lan"`
	Mode         string         `json:"mode"`
	Proxy        string         `json:"proxy"`
	Conflict     bool           `json:"conflict"`
	Service      string         `json:"service"`
	Adapter      string         `json:"adapter"`
	Routes       []string       `json:"routes"`
	RouteCount   int            `json:"routeCount"`
	RoutesActual bool           `json:"routesActual"`
	Settings     TunPreferences `json:"settings"`
	Notices      []string       `json:"notices"`
	Retry        bool           `json:"retry"`
	FreePort     bool           `json:"freePort"`
}

func (e *Engine) healthOverview() map[string]any {
	e.mu.Lock()
	defer e.mu.Unlock()
	s := entryReport{Entry: "已停止", Port: e.preferredPort, Listening: e.listener != nil, Mode: tunnel.Mode().String(), Settings: e.tunPrefs, Adapter: "未启用"}
	if s.Listening {
		s.Port = int(e.proxyPort.Load())
		s.LAN = e.lanActive()
		switch e.activeEntry().mode() {
		case "both":
			s.Entry = "系统代理 + TUN"
		case "system":
			s.Entry = "系统代理"
		case "tun":
			s.Entry = "TUN"
		default:
			s.Entry = "手动代理"
		}
	}
	if e.warning != "" {
		s.Notices = append(s.Notices, "当前配置存在异常，请返回主页面检查配置。")
	}
	e.entryHealth(&s)
	return map[string]any{"local": s, "scenes": e.sceneView(), "link": e.health.link.report(), "nodes": e.health.nodes(tunnel.AllProxies()), "resolvers": healthResolvers()}
}

func (e *Engine) networkHealthAPI(w http.ResponseWriter, r *http.Request) {
	if r.URL.Query().Get("scenes") == "1" {
		e.scenesAPI(w, r)
		return
	}
	switch r.Method {
	case "GET":
		if r.URL.Query().Get("apps") == "1" {
			send(w, e.health.appSnapshot(), nil)
		} else {
			send(w, e.healthOverview(), nil)
		}
	case "POST":
		var q healthRequest
		d := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096))
		d.DisallowUnknownFields()
		if d.Decode(&q) != nil || d.Decode(&struct{}{}) != io.EOF || !q.Confirm {
			send(w, nil, errors.New("请在本机确认要测试的域名和节点"))
			return
		}
		v, err := e.runHealth(r.Context(), q)
		send(w, v, err)
	default:
		http.Error(w, "GET/POST", 405)
	}
}
