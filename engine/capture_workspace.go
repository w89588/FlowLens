package engine

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"unicode"
	"unicode/utf8"

	"github.com/mintfog/sniffy/internal/service"
)

type captureWorkspace struct {
	mu         sync.Mutex
	settings   captureSettings
	queue      chan archiveJob
	trim       chan struct{}
	done       chan struct{}
	enabled    atomic.Bool
	gate       atomic.Pointer[archiveGate]
	files      archiveIndex
	stats      archiveStats
	problem    string
	unreadable bool
}
type captureSettings struct {
	Archive  bool             `json:"archive"`
	Book     requestBook      `json:"requestBook,omitempty"`
	Policy   archivePolicy    `json:"policy"`
	Projects []captureProject `json:"projects"`
}
type captureProject struct {
	Name      string                   `json:"name"`
	Filter    displayFilters           `json:"filter"`
	WithRules bool                     `json:"withRules"`
	Rules     []*service.InterceptRule `json:"rules,omitempty"`
}
type workspaceRequest struct {
	ctx                context.Context
	filtersOnly        bool // MCP project access without permission to change rules
	Template           *requestTemplate
	Environment        *requestEnvironment
	EnvironmentID      string
	Action, Name, Key  string
	ID, Group, Search  string
	Anchor, Cursor     string
	Progressive        bool
	GroupsOnly         bool
	Limit              int
	Favorites          bool
	Policy             *archivePolicy
	Enabled, WithRules bool
	Filter             displayFilters
	Page               int
	From, Until        int64
}

const captureSettingsFile = "capture-projects.dat"
const previousProject = "切换前的自动备份"

func (e *Engine) startCaptureWorkspace(ctx context.Context) {
	c := &e.captureWorkspace
	c.queue = make(chan archiveJob, 2048)
	c.trim = make(chan struct{}, 1)
	c.done = make(chan struct{})
	// Only a missing policy (0.8) inherits the opt-in "all" setting.
	// A present but invalid policy must never widen scope or run retention.
	legacy := true
	b, err := os.ReadFile(filepath.Join(e.home, captureSettingsFile))
	if err == nil {
		b, err = e.openSettings(b)
		if err == nil {
			err = json.Unmarshal(b, &c.settings)
			var fields struct {
				Policy json.RawMessage `json:"policy"`
			}
			if err == nil {
				err = json.Unmarshal(b, &fields)
				legacy = fields.Policy == nil
			}
			clear(b)
		}
	}
	if err != nil && !os.IsNotExist(err) {
		c.problem = "项目设置无法解密或已损坏，已暂停存档并保留原文件"
		c.unreadable = true
		c.settings = captureSettings{}
	}
	if legacy {
		c.settings.Policy.Mode = "all"
	}
	gate, err := compileArchivePolicy(c.settings.Policy)
	if err != nil {
		c.problem = "保存策略无效，已暂停存档。请重新设置。"
		c.settings.Archive = false
		c.settings.Policy = archivePolicy{Mode: "matched"}
	} else if c.settings.Archive {
		c.gate.Store(gate)
		c.enabled.Store(true)
	}
	e.startArchiveWorkers(ctx)
}
func (e *Engine) stopCaptureWorkspace() {
	c := &e.captureWorkspace
	c.enabled.Store(false)
	if c.done != nil {
		<-c.done
	}
}

func (e *Engine) workspaceAPI(w http.ResponseWriter, r *http.Request) {
	var req workspaceRequest
	if r.Method == http.MethodPost {
		d := json.NewDecoder(http.MaxBytesReader(w, r.Body, 512<<10))
		d.DisallowUnknownFields()
		if d.Decode(&req) != nil || d.Decode(&struct{}{}) != io.EOF || req.Action == "" {
			send(w, nil, errors.New("工作台请求格式无效"))
			return
		}
	} else if r.Method != http.MethodGet {
		http.Error(w, "GET / POST", 405)
		return
	}
	req.ctx = r.Context()
	data, err := e.workspaceCommand(req)
	if len(req.Action) < 24 {
		e.logAction("workspace/"+req.Action, err)
	}
	send(w, data, err)
}
func (e *Engine) saveCaptureSettings(s captureSettings) error {
	c := &e.captureWorkspace
	if c.unreadable {
		return errors.New(c.problem)
	}
	data, err := json.Marshal(s)
	if err != nil {
		return errors.New("无法保存工作台设置")
	}
	if err = e.writeRouting(captureSettingsFile, data); err != nil {
		return err
	}
	c.settings = s
	return nil
}

func (e *Engine) readProject(name string, filters displayFilters, withRules bool) captureProject {
	p := captureProject{Name: name, Filter: filters, WithRules: withRules}
	if withRules {
		for _, v := range e.app.Service.Rules() {
			// Never convert time-limited or agent-owned rules to permanent rules.
			if v.CreatedBy == "" && v.ExpiresAt == "" {
				p.Rules = append(p.Rules, v)
			}
		}
	}
	return p
}
func (e *Engine) applyProject(p captureProject, settings captureSettings) error {
	prev := displayFilters{}
	b, err := os.ReadFile(filepath.Join(e.home, "capture-filters.json"))
	if err == nil {
		prev, err = parseFilters(bytes.NewReader(b))
	}
	if err != nil && !os.IsNotExist(err) {
		return errors.New("原过滤设置无法备份，未切换")
	}
	backup := e.readProject(previousProject, prev, p.WithRules)
	settings.Projects = slices.DeleteFunc(settings.Projects, func(v captureProject) bool { return v.Name == previousProject })
	settings.Projects = append(settings.Projects, backup)
	if err = e.saveCaptureSettings(settings); err != nil {
		return err
	}
	if e.storePreference("capture-filters.json", p.Filter) != nil {
		return errors.New("无法写入过滤设置")
	}
	if p.WithRules {
		for _, v := range backup.Rules {
			e.app.Service.DeleteRule(v.ID)
		}
		for _, v := range p.Rules {
			copy := *v
			e.app.Service.CreateRule(&copy)
		}
	}
	return nil
}

func (e *Engine) workspaceCommand(q workspaceRequest) (any, error) {
	switch q.Action {
	case "read", "list", "clean", "favorite", "favorites":
		return e.captureArchive(q)
	}
	if q.Action == "processes" {
		return runningProcessNames(), nil
	}
	if q.Action == "apply" || q.Action == "save" {
		e.mu.Lock()
		defer e.mu.Unlock()
	}
	c := &e.captureWorkspace
	c.mu.Lock()
	defer c.mu.Unlock()
	if q.ctx != nil && q.ctx.Err() != nil {
		return nil, q.ctx.Err()
	}
	settings := c.settings
	switch q.Action {
	case "collections", "request-save", "request-delete", "env-save", "env-delete", "request-preview":
		return e.requestBookCommand(q, settings)
	}
	settings.Projects = slices.Clone(settings.Projects)
	q.Name = strings.TrimSpace(q.Name)
	idx := slices.IndexFunc(settings.Projects, func(p captureProject) bool { return p.Name == q.Name })
	if q.filtersOnly && (q.WithRules || idx >= 0 && settings.Projects[idx].WithRules) {
		return nil, errors.New("含调试规则的项目需要同时授权本地规则管理")
	}
	switch q.Action {
	case "enable", "policy":
		if q.Action == "policy" && q.Policy == nil {
			return nil, errors.New("缺少保存策略")
		}
		if q.Action == "enable" {
			settings.Archive = q.Enabled
		}
		if q.Policy != nil {
			settings.Policy = *q.Policy
		}
		if err := e.changeArchive(settings); err != nil {
			return nil, err
		}
	case "save":
		if q.Name == "" || utf8.RuneCountInString(q.Name) > 64 || strings.IndexFunc(q.Name, unicode.IsControl) >= 0 || q.Name == previousProject {
			return nil, errors.New("请输入 1 至 64 个可见字符作为名称")
		}
		raw, _ := json.Marshal(q.Filter)
		policy, err := parseFilters(bytes.NewReader(raw))
		if err != nil {
			return nil, err
		}
		p := e.readProject(q.Name, policy, q.WithRules)
		if idx < 0 {
			settings.Projects = append(settings.Projects, p)
		} else {
			settings.Projects[idx] = p
		}
		if err = e.saveCaptureSettings(settings); err != nil {
			return nil, err
		}
	case "apply", "delete":
		if idx < 0 {
			return nil, errors.New("项目不存在，请刷新后重试")
		}
		if q.Action == "delete" {
			settings.Projects = slices.Delete(settings.Projects, idx, idx+1)
			if err := e.saveCaptureSettings(settings); err != nil {
				return nil, err
			}
		} else {
			if err := e.applyProject(settings.Projects[idx], settings); err != nil {
				return nil, err
			}
		}
	case "":
	default:
		return nil, errors.New("未知工作台操作")
	}
	projects := []any{}
	for _, p := range c.settings.Projects {
		count := 0
		for _, items := range p.Filter {
			count += len(items)
		}
		projects = append(projects, map[string]any{"name": p.Name, "filters": count, "withRules": p.WithRules, "rules": len(p.Rules)})
	}
	return map[string]any{"enabled": c.settings.Archive, "projects": projects, "warning": c.problem,
		"policy": c.settings.Policy, "storage": c.archiveStatus()}, nil
}
