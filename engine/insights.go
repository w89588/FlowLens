package engine

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"maps"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

// RuleWrapper already records matches on the live rule objects. Never count
// simulated drafts, and skip the application policies prepended by FlowLens.
type ruleCounters struct {
	rules   []C.Rule
	started int64
}

func (e *Engine) bindRuleLabels(cfg *config.Config, p Profile) {
	offset := 0
	policies, _ := applicationPolicies(p.Overrides[appPolicies])
	for _, policy := range policies {
		if policy.Target != "" {
			offset++
		}
	}
	e.ruleStats = ruleCounters{cfg.Rules[min(offset, len(cfg.Rules)):], time.Now().UnixMilli()}
}
func (rc ruleCounters) view(revision string) any {
	hits := make(map[int]uint64)
	for index, r := range rc.rules {
		if tracked, ok := r.(C.RuleWrapper); ok {
			if n := tracked.HitCount(); n > 0 {
				hits[index] = n
			}
		}
	}
	return map[string]any{"since": rc.started, "revision": revision, "hits": hits}
}

const insightFile = "daily-stats.dat"
const dateLayout = "2006-01-02"

type volume struct {
	Up   int64 `json:"up"`
	Down int64 `json:"down"`
}
type probeStats struct {
	Tests  int64 `json:"tests"`
	OK     int64 `json:"ok"`
	Millis int64 `json:"millis"`
	Last   int64 `json:"last"`
}
type dailyStats struct {
	Total  volume                `json:"total"`
	Apps   map[string]volume     `json:"apps"`
	Hosts  map[string]volume     `json:"hosts"`
	Nodes  map[string]volume     `json:"nodes"`
	Probes map[string]probeStats `json:"probes"`
}
type statsStore struct {
	Enabled bool                   `json:"enabled"`
	Days    map[string]*dailyStats `json:"days"`
}
type observedFlow struct {
	info            *statistic.TrackerInfo
	app, host, node string
	prev            volume
	gone            bool
}
type trafficInsights struct {
	mu                        sync.Mutex
	writer                    sync.Mutex
	data                      statsStore
	flows                     map[string]*observedFlow
	epoch                     uint64
	truncated                 bool
	dirty, unreadable, closed bool
	warning                   string
	done                      chan struct{}
}

// Observe the manager's native counters, including short-lived flows that
// disappear between UI refreshes. Never retain a connection or its payload.
var currentInsights atomic.Pointer[trafficInsights]

func statKey(name string) string {
	name = strings.TrimSpace(name)
	if name == "" {
		return "未识别"
	}
	if len(name) > 255 || strings.ContainsAny(name, "\r\n\t@/?#\\") {
		return "其他"
	}
	return name
}

// Node labels commonly contain paths such as "HK/01" or an index "#2".
// Reject URLs and credentials even when aggregating user-defined labels.
func nodeStatKey(name string) string {
	name = strings.TrimSpace(name)
	if name == "" {
		return "未识别"
	}
	if len(name) > 255 || strings.ContainsAny(name, "\r\n\t@?\\") || strings.Contains(name, "://") {
		return "其他"
	}
	return name
}

func (s *trafficInsights) join(id string, i *statistic.TrackerInfo) {
	if i == nil || i.Metadata == nil || i.Metadata.Type == C.INNER {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if !s.data.Enabled || s.closed {
		return
	}
	if len(s.flows) >= 16384 {
		s.truncated = true
		return
	}
	m := i.Metadata
	host := strings.ToLower(strings.TrimSuffix(m.RuleHost(), "."))
	if host == "" && m.DstIP.IsValid() {
		host = m.DstIP.String()
	}
	s.flows[id] = &observedFlow{info: i, app: statKey(healthApp(m)), host: statKey(host), node: nodeStatKey(i.Chain.Last())}
}
func (s *trafficInsights) day(now time.Time) *dailyStats {
	day := now.Format(dateLayout)
	d := s.data.Days[day]
	if d == nil {
		d = &dailyStats{Apps: map[string]volume{}, Hosts: map[string]volume{}, Nodes: map[string]volume{}, Probes: map[string]probeStats{}}
		s.data.Days[day] = d
		s.prune(now)
	}
	return d
}
func (s *trafficInsights) prune(now time.Time) {
	first, last := now.AddDate(0, 0, -29).Format(dateLayout), now.Format(dateLayout)
	for k := range s.data.Days {
		if k < first || k > last {
			delete(s.data.Days, k)
			s.dirty = true
		}
	}
}
func addVolume(m map[string]volume, key string, limit int, v volume) {
	if _, seen := m[key]; !seen && len(m) >= limit {
		key = "其他"
	}
	prev := m[key]
	m[key] = volume{prev.Up + v.Up, prev.Down + v.Down}
}

// Sample at short intervals for midnight boundaries. One extra pass after
// Leave covers a final write and a Join concurrent with the first sweep.
func (s *trafficInsights) sample(now time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.prune(now)
	var d *dailyStats
	for id, f := range s.flows {
		gone := statistic.DefaultManager.Get(id) == nil
		v := volume{f.info.UploadTotal.Load(), f.info.DownloadTotal.Load()}
		delta := volume{max(0, v.Up-f.prev.Up), max(0, v.Down-f.prev.Down)}
		f.prev = v
		if delta.Up > 0 || delta.Down > 0 {
			if d == nil {
				d = s.day(now)
			}
			d.Total.Up += delta.Up
			d.Total.Down += delta.Down
			addVolume(d.Apps, f.app, 512, delta)
			addVolume(d.Hosts, f.host, 2048, delta)
			addVolume(d.Nodes, f.node, 512, delta)
			s.dirty = true
		}
		if gone && f.gone {
			delete(s.flows, id)
		}
		f.gone = gone
	}
}
func skipSample(uint16, error) {}
func (s *trafficInsights) probe(name string) func(uint16, error) {
	if s == nil {
		return skipSample
	}
	s.mu.Lock()
	enabled, epoch := s.data.Enabled, s.epoch
	s.mu.Unlock()
	if !enabled || name == "" {
		return skipSample
	}
	return func(ms uint16, err error) {
		s.mu.Lock()
		defer s.mu.Unlock()
		if !s.data.Enabled || s.epoch != epoch || s.closed {
			return
		}
		now := time.Now()
		d := s.day(now)
		key := nodeStatKey(name)
		if _, ok := d.Probes[key]; !ok && len(d.Probes) >= 512 {
			key = "其他"
		}
		v := d.Probes[key]
		v.Tests++
		if err == nil && ms > 0 {
			v.OK++
			v.Millis += int64(ms)
		}
		v.Last = now.UnixMilli()
		d.Probes[key] = v
		s.dirty = true
	}
}
func (e *Engine) startInsights(ctx context.Context) {
	s := &e.insights
	s.done = make(chan struct{})
	s.flows = map[string]*observedFlow{}
	s.data.Days = map[string]*dailyStats{}
	file := filepath.Join(e.home, insightFile)
	data, err := os.ReadFile(file)
	if err == nil {
		var plain []byte
		if strings.HasPrefix(string(data[:min(len(data), len(localHeader))]), localHeader) {
			plain, err = e.openSettings(data)
		} else {
			err = errors.New("missing header")
		}
		if err == nil {
			err = json.Unmarshal(plain, &s.data)
		}
		if s.data.Days == nil {
			err = errors.New("invalid stats")
		}
		for _, d := range s.data.Days {
			if d == nil || d.Hosts == nil || d.Apps == nil || d.Nodes == nil || d.Probes == nil {
				err = errors.New("invalid counters")
				break
			}
		}
	}
	if err != nil && !os.IsNotExist(err) {
		s.unreadable = true
		s.data = statsStore{Days: map[string]*dailyStats{}}
		s.warning = "本地统计无法读取，已暂停记录并保留原文件。可清空统计后重新启用。"
	}
	s.prune(time.Now())
	currentInsights.Store(s)
	go func() {
		defer close(s.done)
		tick := time.NewTicker(2 * time.Second)
		defer tick.Stop()
		n := 0
		for {
			select {
			case <-ctx.Done():
				return
			case now := <-tick.C:
				s.sample(now)
				n++
				if n%30 == 0 {
					_ = e.flushInsights()
				}
			}
		}
	}()
}
func (e *Engine) stopInsights() {
	s := &e.insights
	if s.done == nil {
		return
	}
	currentInsights.CompareAndSwap(s, nil)
	<-s.done
	s.mu.Lock()
	s.closed = true
	s.mu.Unlock()
	s.sample(time.Now())
	_ = e.flushInsights()
}
func (e *Engine) flushInsights() error {
	s := &e.insights
	s.writer.Lock()
	defer s.writer.Unlock()
	s.mu.Lock()
	if !s.dirty || s.unreadable {
		s.mu.Unlock()
		return nil
	}
	s.dirty = false
	// Clone under our own short lock. Local key access and disk IO must not
	// stall proxy control or connection creation.
	snap := s.data.snapshot()
	s.mu.Unlock()
	err := e.persistInsights(snap)
	s.mu.Lock()
	defer s.mu.Unlock()
	if err != nil {
		s.dirty = true
		s.warning = insightSaveWarning(s.data.Enabled)
		return errors.New(s.warning)
	}
	s.warning = ""
	return nil
}

func (data statsStore) snapshot() statsStore {
	snap := statsStore{Enabled: data.Enabled, Days: make(map[string]*dailyStats, len(data.Days))}
	for day, d := range data.Days {
		snap.Days[day] = &dailyStats{d.Total, maps.Clone(d.Apps), maps.Clone(d.Hosts), maps.Clone(d.Nodes), maps.Clone(d.Probes)}
	}
	return snap
}

func (e *Engine) persistInsights(snap statsStore) error {
	body, err := json.Marshal(snap)
	if err != nil {
		return err
	}
	defer clear(body)
	return e.writeRouting(insightFile, body)
}

func insightSaveWarning(enabled bool) string {
	if !enabled {
		return "本次已暂停统计，但未保存暂停设置。重启后可能恢复，请检查磁盘空间和系统密钥。"
	}
	return "统计未写入，请检查磁盘和系统密钥。"
}

// Serialize commands with the periodic writer. Enabling and clearing become
// visible only after the encrypted replacement succeeds. A pause takes effect
// immediately even if it cannot be persisted and is retried on the next flush.
func (e *Engine) configureInsights(action string) error {
	s := &e.insights
	s.writer.Lock()
	defer s.writer.Unlock()
	s.mu.Lock()
	if s.closed || (s.unreadable && action != "clear") {
		s.mu.Unlock()
		return errors.New("原统计无法打开，请先清空统计")
	}
	var candidate statsStore
	switch action {
	case "clear":
		candidate = statsStore{Enabled: s.data.Enabled, Days: map[string]*dailyStats{}}
	case "enable":
		if s.data.Enabled {
			s.mu.Unlock()
			return nil
		}
		candidate = s.data.snapshot()
		candidate.Enabled = true
	case "disable":
		s.data.Enabled = false
		s.epoch++
		clear(s.flows)
		s.dirty = false
		candidate = s.data.snapshot()
	default:
		s.mu.Unlock()
		return errors.New("统计操作无效")
	}
	s.mu.Unlock()
	err := e.persistInsights(candidate)
	s.mu.Lock()
	defer s.mu.Unlock()
	if err != nil {
		switch action {
		case "disable":
			s.dirty = true
			s.warning = insightSaveWarning(false)
			return errors.New(s.warning)
		case "clear":
			return errors.New("无法清空统计，原记录已保留，请检查磁盘空间和系统密钥")
		default:
			return errors.New("无法保存统计设置，未开启统计，请检查磁盘空间和系统密钥")
		}
	}
	if action == "clear" {
		s.data = candidate
		s.truncated, s.dirty, s.unreadable = false, false, false
		s.epoch++
		clear(s.flows)
	} else if action == "enable" {
		s.epoch++
		s.data.Enabled = true
	}
	s.warning = ""
	return nil
}

func (e *Engine) insightsAPI(w http.ResponseWriter, r *http.Request) {
	s := &e.insights
	now := time.Now()
	date := r.URL.Query().Get("day")
	if date == "" {
		date = now.Format(dateLayout)
	}
	if _, err := time.Parse(dateLayout, date); err != nil {
		send(w, nil, errors.New("日期不正确"))
		return
	}
	s.sample(now)
	switch r.Method {
	case "GET":
	case "POST":
		var cmd struct {
			Action  string
			Confirm bool
		}
		dec := json.NewDecoder(r.Body)
		dec.DisallowUnknownFields()
		if dec.Decode(&cmd) != nil || dec.Decode(&struct{}{}) != io.EOF || !cmd.Confirm || (cmd.Action != "enable" && cmd.Action != "disable" && cmd.Action != "clear") {
			send(w, nil, errors.New("请确认本地统计操作"))
			return
		}
		if err := e.configureInsights(cmd.Action); err != nil {
			send(w, nil, err)
			return
		}
	default:
		http.Error(w, "GET / POST", 405)
		return
	}
	s.mu.Lock()
	history := make([]any, 0, len(s.data.Days))
	for _, day := range slices.Sorted(maps.Keys(s.data.Days)) {
		d := s.data.Days[day]
		history = append(history, map[string]any{"day": day, "total": d.Total, "probes": maps.Clone(d.Probes)})
	}
	var selected *dailyStats
	if d := s.data.Days[date]; d != nil {
		selected = &dailyStats{d.Total, maps.Clone(d.Apps), maps.Clone(d.Hosts), maps.Clone(d.Nodes), nil}
	}
	warning := s.warning
	if s.truncated {
		warning += " 并发连接超出统计容量，部分流量未计入。"
	}
	result := map[string]any{"enabled": s.data.Enabled, "day": date, "today": now.Format(dateLayout), "selected": selected, "history": history, "warning": warning}
	s.mu.Unlock()
	send(w, result, nil)
}
