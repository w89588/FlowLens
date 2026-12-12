package engine

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"hash/maphash"
	"io"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mihomo/common/utils"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

const smartURL = "https://www.gstatic.com/generate_204"
const smartNodeLimit = 8
const smartCooldown = 3 * time.Minute

var smartSeed = maphash.MakeSeed()

func smartID(name string) string { return strconv.FormatUint(maphash.String(smartSeed, name), 16) }

type smartSelector interface {
	topologyGroup
	Set(string) error
}

type smartGroup struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Count    int    `json:"count"`
	raw      string
	proxy    C.Proxy
	selector smartSelector
	members  []C.Proxy
}

type smartNode struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Kind        string `json:"kind"`
	Samples     int    `json:"samples"`
	Failures    int    `json:"failures"`
	Consecutive int    `json:"consecutive"`
	Median      int    `json:"median"`
	Score       int    `json:"score"`
	Available   bool   `json:"available"`
	At          int64  `json:"at"`
	proxy       C.Proxy
}
type smartTable struct {
	Group       string      `json:"group"`
	Current     string      `json:"current"`
	CurrentName string      `json:"currentName"`
	Revision    string      `json:"revision"`
	Nodes       []smartNode `json:"nodes"`
	Best        string      `json:"best"`
	Reason      string      `json:"reason"`
	Switch      bool        `json:"switch"`
	byID        map[string]smartNode
}

func smartGroups(all map[string]C.Proxy) []smartGroup {
	names := []string{}
	for name, p := range all {
		if p != nil && p.Type() == C.Selector {
			names = append(names, name)
		}
	}
	slices.Sort(names)
	out := []smartGroup{}
	for _, name := range names {
		g, ok := all[name].Adapter().(smartSelector)
		if !ok {
			continue
		}
		nodes := g.Proxies()
		out = append(out, smartGroup{ID: smartID(name), Name: topologyLabel(name, len(out)+1), Count: len(nodes), raw: name, proxy: all[name], selector: g, members: nodes})
	}
	return out
}

func smartStats(now time.Time, p C.Proxy, i int) smartNode {
	v := smartNode{ID: smartID(p.Name()), Name: topologyLabel(p.Name(), i), Kind: p.Type().String(), proxy: p}
	// Only use this test destination. Other provider-specific URL histories
	// may have different latency, status criteria and privacy expectations.
	h, ok := p.(interface{ DelayHistoryForTestUrl(string) []C.DelayHistory })
	if !ok {
		return v
	}
	measurements := h.DelayHistoryForTestUrl(smartURL)
	delays := []int{}
	for j := len(measurements) - 1; j >= 0 && v.Samples < 5; j-- {
		d := measurements[j]
		if age := now.Sub(d.Time); age < 0 || age > 10*time.Minute {
			continue
		}
		if v.Samples == 0 {
			v.At = d.Time.UnixMilli()
		}
		if d.Delay == 0 {
			v.Failures++
			if len(delays) == 0 {
				v.Consecutive++
			}
		} else {
			delays = append(delays, int(d.Delay))
		}
		v.Samples++
	}
	if len(delays) > 0 {
		slices.Sort(delays)
		v.Median = (delays[len(delays)/2] + delays[(len(delays)-1)/2]) / 2
		v.Score = v.Median + 300*v.Failures/v.Samples
		v.Available = v.Consecutive == 0 && p.AliveForTestUrl(smartURL)
	}
	return v
}

func smartMembers(g smartGroup, epoch uint64, now time.Time) smartTable {
	current := g.selector.Now()
	table := smartTable{Group: g.ID, Current: smartID(current), CurrentName: topologyLabel(current, 0), byID: map[string]smartNode{}, Nodes: []smartNode{}}
	var rev maphash.Hash
	rev.SetSeed(smartSeed)
	fmt.Fprintf(&rev, "%d/%p/%s/", epoch, g.proxy, table.Current)
	for _, p := range g.members {
		// Never unwrap a child group or replace a DIRECT / REJECT policy.
		if p == nil || p.Type() < C.Shadowsocks || p.Type() > C.GostRelay {
			continue
		}
		id := smartID(p.Name())
		if _, ok := table.byID[id]; ok {
			continue
		}
		fmt.Fprintf(&rev, "%p/%s/", p, id)
		n := smartStats(now, p, len(table.Nodes)+1)
		table.Nodes = append(table.Nodes, n)
		table.byID[id] = n
		if id == table.Current {
			table.CurrentName = n.Name
		}
	}
	table.Revision = strconv.FormatUint(rev.Sum64(), 16)
	return table
}

func (t *smartTable) recommend(scope []string) {
	best := smartNode{}
	for _, n := range t.Nodes {
		if len(scope) > 0 && !slices.Contains(scope, n.ID) {
			continue
		}
		if !n.Available || n.Samples-n.Failures < 2 || 2*n.Failures >= n.Samples {
			continue
		}
		if best.ID == "" || n.Score < best.Score || n.Score == best.Score && n.ID == t.Current {
			best = n
		}
	}
	t.Best = best.ID
	cur := t.byID[t.Current]
	t.Switch = false
	switch {
	case cur.ID == "":
		t.Reason = "当前出口是内置策略或子组。请先手动选择一个代理节点。"
	case best.ID == "":
		t.Reason = "尚无足够的成功样本。至少需要两次成功，且最近一次可用。"
	case best.ID == cur.ID:
		t.Reason = "当前出口已是优先选择。"
	case cur.Consecutive >= 2:
		t.Reason = "当前节点连续探测失败，建议切换到可用出口。"
		t.Switch = true
	case cur.Samples < 2 || !cur.Available:
		t.Reason = "当前节点样本不足或出现单次失败，继续观察。"
	case cur.Score-best.Score < 30 || best.Score*5 > cur.Score*4:
		t.Reason = "综合得分差距较小，保持当前出口。"
	default:
		t.Switch = true
		t.Reason = "推荐节点的延迟和失败惩罚合计至少低 30 分，且改善达到 20%。"
	}
}

// All state changes and selector writes are serialised by Engine.mu. A grant is
// tied to this exact group instance and to the authorised proxy instances.
type smartGrant struct {
	group              smartGroup
	scope              []string
	proxies            []C.Proxy
	expected           string
	auto               bool
	interval           time.Duration
	next               time.Time
	contender          string
	observed           time.Time
	anchor, challenger int64
}
type smartRouting struct {
	changes              uint64
	epoch                uint64
	grant                *smartGrant
	cancel               context.CancelFunc
	jobGroup             string
	nextTest, lastSwitch time.Time
	message              string
}

func (e *Engine) smartRevision() uint64 { return e.smart.changes }

func (s *smartRouting) stop(reason string) {
	if s.cancel != nil {
		s.cancel()
	}
	s.grant = nil
	s.epoch++
	s.message = reason
}
func (e *Engine) smartReset() {
	s := &e.smart
	if s.grant != nil || s.cancel != nil {
		s.stop("网络已停止或配置发生变化，原授权已撤销。")
	} else {
		s.epoch++
		s.message = ""
	}
	s.lastSwitch = time.Time{}
}
func (e *Engine) smartManual(group string) {
	s := &e.smart
	if (s.grant != nil && s.grant.group.raw == group) || s.jobGroup == group && s.cancel != nil {
		s.stop("已检测到手动选择，智能选路已暂停。")
	} else {
		s.epoch++
	}
}
func (g *smartGrant) valid(p C.Proxy) bool {
	if p != g.group.proxy || g.group.selector.Now() != g.expected {
		return false
	}
	live := g.group.selector.Proxies()
	for _, a := range g.proxies {
		if !slices.Contains(live, a) {
			return false
		}
	}
	return true
}

func (s *smartRouting) consider(table smartTable, now time.Time) {
	g := s.grant
	if g == nil || !g.auto {
		return
	}
	if !table.Switch || now.Sub(s.lastSwitch) < smartCooldown {
		g.contender = ""
		return
	}
	a, b := table.byID[table.Current], table.byID[table.Best]
	if g.contender != b.ID {
		g.contender = b.ID
		g.observed = now
		g.anchor, g.challenger = a.At, b.At
		return
	}
	if a.At <= g.anchor || b.At <= g.challenger || now.Sub(g.observed) < 15*time.Second {
		return
	}
	if !g.valid(g.group.proxy) || !slices.Contains(g.proxies, b.proxy) {
		s.stop("成员或选择发生变化，已撤销授权。")
		return
	}
	if g.group.selector.Set(b.proxy.Name()) != nil {
		s.stop("出口切换失败，已暂停自动选路。")
		return
	}
	s.lastSwitch = now
	s.changes++
	g.expected = b.proxy.Name()
	g.contender = ""
	s.message = "已切换到 " + b.Name + "，仅对后续新连接生效。"
	s.epoch++
}

func smartProbe(ctx context.Context, nodes []C.Proxy) { runSmartProbe(ctx, nodes, nil) }

func runSmartProbe(ctx context.Context, nodes []C.Proxy, stats *trafficInsights) {
	jobs := make(chan C.Proxy, len(nodes))
	for _, node := range nodes {
		jobs <- node
	}
	close(jobs)
	var wg sync.WaitGroup
	expected, _ := utils.NewUnsignedRanges[uint16]("204")
	for i := 0; i < min(2, len(nodes)); i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for p := range jobs {
				if ctx.Err() != nil {
					return
				}
				inner, cancel := context.WithTimeout(ctx, 6*time.Second)
				sample := stats.probe(p.Name())
				delay, err := p.URLTest(inner, smartURL, expected)
				if ctx.Err() == nil {
					sample(delay, err)
				}
				cancel()
			}
		}()
	}
	wg.Wait()
}

func (e *Engine) smartProbeLocked(group string, nodes []C.Proxy, now time.Time) {
	s := &e.smart
	ctx, cancel := context.WithTimeout(e.lifecycle, 28*time.Second)
	s.cancel = cancel
	s.jobGroup = group
	s.nextTest = now.Add(20 * time.Second)
	go func() {
		defer cancel()
		runSmartProbe(ctx, nodes, &e.insights)
		e.mu.Lock()
		defer e.mu.Unlock()
		// Keep cancel non-nil until every worker has returned. Even after
		// revocation, a new run cannot acquire this slot during cleanup.
		s.cancel = nil
		s.jobGroup = ""
	}()
}

func (e *Engine) smartTick(now time.Time) {
	e.mu.Lock()
	defer e.mu.Unlock()
	s := &e.smart
	g := s.grant
	if g == nil {
		return
	}
	if e.proxyPort.Load() == 0 || e.lifecycle == nil || e.lifecycle.Err() != nil || !g.valid(tunnel.AllProxies()[g.group.raw]) {
		s.stop("网络、策略组或所选成员发生变化，原授权已撤销。")
		return
	}
	if s.cancel != nil {
		return
	}
	if g.auto {
		t := smartMembers(smartGroup{ID: g.group.ID, proxy: g.group.proxy, selector: g.group.selector, members: g.proxies}, s.epoch, now)
		t.recommend(g.scope)
		s.consider(t, now)
	}
	if s.grant != nil && g.interval > 0 && !now.Before(g.next) && !now.Before(s.nextTest) {
		e.smartProbeLocked(g.group.raw, g.proxies, now)
		g.next = now.Add(g.interval)
	}
}

func (e *Engine) startSmart(ctx context.Context) {
	go func() {
		ticker := time.NewTicker(5 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case now := <-ticker.C:
				e.smartTick(now)
			}
		}
	}()
}

type smartCommand struct {
	Action, Group, Revision, Target string
	Nodes                           []string
	ConfirmProbe, ConfirmSwitch     bool
	Interval                        int
}

func (e *Engine) smartAction(q smartCommand, g smartGroup, t smartTable, now time.Time) error {
	s := &e.smart
	if q.Action == "pause" {
		s.stop("授权已撤销，保留当前出口。")
		return nil
	}
	if s.grant != nil || s.cancel != nil {
		return errors.New("请先暂停现有任务或等待当前探测结束")
	}
	if q.Revision != t.Revision || q.Group != g.ID || g.ID == "" || smartID(g.selector.Now()) != t.Current {
		return errors.New("策略组或当前出口已变化，请刷新重试")
	}
	if len(q.Nodes) < 1 || len(q.Nodes) > smartNodeLimit {
		return errors.New("请选择 1 至 8 个代理节点")
	}
	nodes := make([]C.Proxy, 0, len(q.Nodes))
	for _, id := range q.Nodes {
		p := t.byID[id].proxy
		if p == nil || slices.Contains(nodes, p) {
			return errors.New("请重新选择当前组内的代理节点")
		}
		nodes = append(nodes, p)
	}
	if q.Action != "probe" && (!slices.Contains(q.Nodes, t.Current) || len(nodes) < 2) {
		return errors.New("候选范围必须包含当前代理出口及至少一个备选节点")
	}
	if q.Action == "probe" || q.Action == "enable" && q.Interval != 0 {
		if !q.ConfirmProbe || now.Before(s.nextTest) || e.lifecycle == nil || e.lifecycle.Err() != nil {
			return errors.New("需要单独授权固定地址探测，两次探测至少间隔 20 秒")
		}
	}
	switch q.Action {
	case "probe":
		e.smartProbeLocked(g.raw, nodes, now)
		return nil
	case "enable":
		if e.proxyPort.Load() == 0 || e.lifecycle == nil || e.lifecycle.Err() != nil {
			return errors.New("请先启动网络入口")
		}
		if !slices.Contains([]int{0, 60, 180, 300}, q.Interval) || (!q.ConfirmSwitch && q.Interval == 0) {
			return errors.New("请选择要授权的功能和有效间隔")
		}
		s.epoch++
		s.grant = &smartGrant{group: g, scope: slices.Clone(q.Nodes), proxies: nodes, expected: g.selector.Now(), auto: q.ConfirmSwitch, interval: time.Duration(q.Interval) * time.Second, next: now}
		s.message = "本次运行已授权。"
		return nil
	case "switch":
		t.recommend(q.Nodes)
		if !q.ConfirmSwitch || !t.Switch || q.Target != t.Best {
			return errors.New("推荐已变化或未授权，请刷新后确认")
		}
		if g.selector.Set(t.byID[q.Target].proxy.Name()) != nil {
			return errors.New("无法切换当前出口")
		}
		s.lastSwitch = now
		s.changes++
		s.message = "已按确认切换本次运行的出口。"
		s.epoch++
		return nil
	default:
		return errors.New("未知选路操作")
	}
}
func (t smartTable) validScope(scope []string) bool {
	if len(scope) == 0 || len(scope) > smartNodeLimit || t.byID[t.Current].proxy != nil && !slices.Contains(scope, t.Current) {
		return false
	}
	for i, id := range scope {
		if t.byID[id].proxy == nil || slices.Contains(scope[:i], id) {
			return false
		}
	}
	return true
}

func (e *Engine) smartAPI(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	if r.Method == http.MethodPost {
		var q smartCommand
		d := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096))
		d.DisallowUnknownFields()
		if d.Decode(&q) != nil || d.Decode(&struct{}{}) != io.EOF {
			send(w, nil, errors.New("请检查选路请求"))
			return
		}
		e.mu.Lock()
		var g smartGroup
		var t smartTable
		now := time.Now()
		if q.Action != "pause" {
			for _, item := range smartGroups(tunnel.AllProxies()) {
				if item.ID == q.Group {
					g = item
					t = smartMembers(g, e.smart.epoch, now)
					break
				}
			}
		}
		err := e.smartAction(q, g, t, now)
		e.mu.Unlock()
		send(w, true, err)
		return
	}
	if r.Method != http.MethodGet {
		http.Error(w, "GET required", http.StatusMethodNotAllowed)
		return
	}
	q := r.URL.Query()
	scope := []string{}
	if text := q.Get("nodes"); text != "" && len(text) < 180 {
		scope = strings.Split(text, ",")
	}
	id := q.Get("group")
	e.mu.Lock()
	s := &e.smart
	groups := smartGroups(tunnel.AllProxies())
	now := time.Now()
	out := map[string]any{"groups": groups, "running": e.proxyPort.Load() > 0, "busy": s.cancel != nil, "message": s.message, "wait": max(0, int(s.nextTest.Sub(now).Seconds()+.99)), "cooldown": max(0, int(s.lastSwitch.Add(smartCooldown).Sub(now).Seconds()+.99))}
	if a := s.grant; a != nil {
		id = a.group.ID
		scope = a.scope
		out["enabled"] = true
		out["auto"] = a.auto
		out["interval"] = int(a.interval.Seconds())
		out["pending"] = a.contender
	}
	if len(groups) > 0 {
		g := groups[0]
		for _, item := range groups {
			if item.ID == id {
				g = item
				break
			}
			if g.raw == "GLOBAL" && item.raw != "GLOBAL" && item.Count >= 2 {
				g = item
			}
		}
		t := smartMembers(g, s.epoch, now)
		if id != g.ID || !t.validScope(scope) {
			scope = nil
			if t.byID[t.Current].proxy != nil {
				scope = append(scope, t.Current)
			}
			for _, n := range t.Nodes {
				if len(scope) >= smartNodeLimit {
					break
				}
				if n.ID != t.Current {
					scope = append(scope, n.ID)
				}
			}
		}
		t.recommend(scope)
		out["table"] = t
		out["scope"] = scope
	}
	e.mu.Unlock()
	send(w, out, nil)
}
