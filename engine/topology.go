package engine

import (
	"cmp"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/netip"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"

	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

const (
	topologyMaxNodes  = 8192
	topologyMaxGroups = 512
	topologyMaxEdges  = 65536
	topologyMaxFlows  = 16384
	topologyMaxPaths  = 256
	topologyMaxDepth  = 32
	topologyTTL       = 8 * time.Second
)

type topologyNode struct {
	Name    string `json:"name"`
	Kind    string `json:"kind"`
	Group   bool   `json:"group,omitempty"`
	Members []int  `json:"members,omitempty"`
	Count   int    `json:"count,omitempty"`
}

type topologyTotals struct {
	Active   int   `json:"active"`
	Upload   int64 `json:"upload"`
	Download int64 `json:"download"`
	Up       int64 `json:"up"`
	Down     int64 `json:"down"`
}

type topologyPath struct {
	Hops []int `json:"hops"`
	topologyTotals
}

type topologySnapshot struct {
	At       int64          `json:"at"`
	Mode     string         `json:"mode"`
	Revision string         `json:"revision"`
	Nodes    []topologyNode `json:"nodes,omitempty"`
	Selected map[int]int    `json:"selected"`
	Paths    []topologyPath `json:"paths"`
	Ready    bool           `json:"ready"`
	Limited  bool           `json:"limited,omitempty"`
	topologyTotals
}

type topologyBytes struct{ up, down int64 }

// Request-driven snapshots only. The short-lived baseline holds byte counters,
// never connection metadata, packet bodies, credentials or a connection log.
type topologyState struct {
	mu    sync.Mutex
	prior map[[16]byte]topologyBytes
	last  time.Time
	view  topologySnapshot
}

type topologyGroup interface {
	Proxies() []C.Proxy
	Now() string
}

// Some providers embed an endpoint in the human-readable alias.
var topologyEndpoint = regexp.MustCompile(`(?i)([a-z0-9-]+\.)+[a-z]{2,}\b|(\d{1,3}\.){3}\d{1,3}|[a-z0-9_.-]+:\d{2,5}\b`)

func topologyLabel(name string, id int) string {
	_, ipErr := netip.ParseAddr(name)
	_, pairErr := netip.ParseAddrPort(name)
	if name == "" || len(name) > 192 || strings.ContainsAny(name, "@/?#\\") ||
		nodeLabelUnsafe(name, nil) || topologyEndpoint.MatchString(name) || ipErr == nil || pairErr == nil {
		return fmt.Sprintf("已隐藏名称 · %d", id)
	}
	return name
}

// Use integer references into a sorted list. A name is never used as a key in
// the response, even when two sensitive labels would otherwise collapse.
func (s *topologySnapshot) graph(proxies map[string]C.Proxy) map[string]int {
	var groups, others []string
	for name, p := range proxies {
		if p == nil {
			continue
		}
		if _, ok := p.Adapter().(topologyGroup); ok {
			groups = append(groups, name)
		} else {
			others = append(others, name)
		}
	}
	slices.Sort(groups)
	slices.Sort(others)
	if len(groups) > topologyMaxGroups {
		groups = groups[:topologyMaxGroups]
		s.Limited = true
	}
	// Reserve id 0 for connections that outlived a configuration change.
	s.Nodes = []topologyNode{{Name: "旧配置或未知节点", Kind: "Unknown"}}
	s.Selected = make(map[int]int, len(groups))
	ids := make(map[string]int, min(topologyMaxNodes, len(proxies)))
	add := func(name string, group bool) int {
		if id := ids[name]; id != 0 {
			return id
		}
		p := proxies[name]
		if p == nil || name == "" {
			return 0
		}
		if len(ids) >= topologyMaxNodes {
			s.Limited = true
			return 0
		}
		id := len(s.Nodes)
		ids[name] = id
		s.Nodes = append(s.Nodes, topologyNode{Name: topologyLabel(name, id), Kind: p.Type().String(), Group: group})
		return id
	}
	for _, name := range groups {
		add(name, true)
	}
	// Prefer the selected exits on unusually large subscriptions.
	if len(proxies) > topologyMaxNodes {
		for _, name := range groups {
			now := proxies[name].Adapter().(topologyGroup).Now()
			if now != "" {
				add(now, false)
			}
		}
	}
	for _, name := range others {
		if len(ids) >= topologyMaxNodes {
			s.Limited = true
			break
		}
		add(name, false)
	}
	budget := topologyMaxEdges
	for _, name := range groups {
		i := ids[name]
		g := proxies[name].Adapter().(topologyGroup)
		if now := g.Now(); now != "" {
			s.Selected[i] = ids[now]
		}
		members := g.Proxies()
		n := &s.Nodes[i]
		n.Count = len(members)
		n.Members = make([]int, 0, min(len(members), budget))
		for _, p := range members[:min(len(members), budget)] {
			if p != nil && ids[p.Name()] != 0 {
				n.Members = append(n.Members, ids[p.Name()])
			}
		}
		budget -= min(len(members), budget)
		if n.Count != len(n.Members) {
			s.Limited = true
		}
	}
	return ids
}

type topologyRoute struct {
	ids  [topologyMaxDepth]uint16
	size int
}

// Mihomo appends the outbound proxy first, then its wrapping groups. Reverse
// the chain for the UI. Do not infer an established path from a group's Now().
func (s *topologySnapshot) collect(now, last time.Time, ids map[string]int, old map[[16]byte]topologyBytes, each func(func(*statistic.TrackerInfo) bool)) map[[16]byte]topologyBytes {
	current := make(map[[16]byte]topologyBytes)
	byRoute := map[topologyRoute]int{}
	s.Paths = []topologyPath{}
	elapsed := now.Sub(last)
	s.Ready = elapsed > 0 && elapsed < topologyTTL && old != nil
	visited := 0
	each(func(info *statistic.TrackerInfo) bool {
		visited++
		if visited > topologyMaxFlows {
			s.Limited = true
			return false
		}
		if info == nil || info.Metadata == nil || info.Metadata.Type == C.INNER || len(info.Chain) == 0 {
			return true
		}
		var route topologyRoute
		for i := len(info.Chain) - 1; i >= 0; i-- {
			if route.size == topologyMaxDepth {
				s.Limited = true
				route.ids[topologyMaxDepth-1] = 0
				break
			}
			route.ids[route.size] = uint16(ids[info.Chain[i]])
			route.size++
		}
		index, ok := byRoute[route]
		if !ok {
			index = len(s.Paths)
			byRoute[route] = index
			hops := make([]int, route.size)
			for i := range hops {
				hops[i] = int(route.ids[i])
			}
			s.Paths = append(s.Paths, topologyPath{Hops: hops})
		}
		b := topologyBytes{max(0, info.UploadTotal.Load()), max(0, info.DownloadTotal.Load())}
		current[info.UUID] = b
		prev, known := old[info.UUID]
		for _, row := range []*topologyTotals{&s.topologyTotals, &s.Paths[index].topologyTotals} {
			row.Active++
			row.Upload += b.up
			row.Download += b.down
			if s.Ready && (known || !info.Start.Before(last)) {
				row.Up += max(0, b.up-prev.up)
				row.Down += max(0, b.down-prev.down)
			}
		}
		return true
	})
	rates := func(row *topologyTotals) {
		if s.Ready {
			row.Up = int64(float64(row.Up)/elapsed.Seconds() + .5)
			row.Down = int64(float64(row.Down)/elapsed.Seconds() + .5)
		}
	}
	rates(&s.topologyTotals)
	for i := range s.Paths {
		rates(&s.Paths[i].topologyTotals)
	}
	slices.SortFunc(s.Paths, func(a, b topologyPath) int {
		return cmp.Or(cmp.Compare(b.Up+b.Down, a.Up+a.Down), cmp.Compare(b.Active, a.Active), slices.Compare(a.Hops, b.Hops))
	})
	if len(s.Paths) > topologyMaxPaths {
		s.Paths = slices.Clone(s.Paths[:topologyMaxPaths])
		s.Limited = true
	}
	return current
}

func (e *Engine) topologyView(revision string) topologySnapshot {
	state := &e.topology
	state.mu.Lock()
	defer state.mu.Unlock()
	if time.Since(state.last) >= time.Second {
		var s topologySnapshot
		var ids map[string]int
		// The controller can replace groups or select a different exit. Take
		// the same lock only while reading the effective topology.
		func() {
			e.mu.Lock()
			defer e.mu.Unlock()
			s.Mode = tunnel.Mode().String()
			ids = s.graph(tunnel.AllProxies())
		}()
		graph, _ := json.Marshal(s.Nodes)
		digest := sha256.Sum256(graph)
		s.Revision = hex.EncodeToString(digest[:12])
		now := time.Now()
		s.At = now.UnixMilli()
		state.prior = s.collect(now, state.last, ids, state.prior, func(add func(*statistic.TrackerInfo) bool) {
			statistic.DefaultManager.Range(func(t statistic.Tracker) bool { return add(t.Info()) })
		})
		state.last = now
		state.view = s
		time.AfterFunc(topologyTTL, func() {
			state.mu.Lock()
			defer state.mu.Unlock()
			if state.last == now {
				state.prior = nil
				state.view = topologySnapshot{}
				state.last = time.Time{}
			}
		})
	}
	out := state.view
	if revision == out.Revision {
		out.Nodes = nil
	}
	return out
}

func (e *Engine) topologyAPI(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		http.Error(w, "GET required", http.StatusMethodNotAllowed)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	send(w, e.topologyView(r.URL.Query().Get("graph")), nil)
}
