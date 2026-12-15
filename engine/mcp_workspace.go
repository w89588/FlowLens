//go:build windows || (linux && fnos)

package engine

import (
	"context"
	"errors"
	"maps"
	"net/http"
	"time"

	"github.com/mintfog/sniffy/internal/flow"
	"github.com/mintfog/sniffy/internal/service"
	sdk "github.com/modelcontextprotocol/go-sdk/mcp"
)

// Keep the action sets disjoint. Never forward an arbitrary action or a path
// supplied by an MCP caller to the local management API.
func (e *Engine) registerWorkspaceTools(server *sdk.Server, has func(string) bool) {
	if has("workspace") {
		addMCPTool(server, "manage_capture_project", "按 name 管理抓包项目。save 保存 filter 及可选 withRules，apply 应用并备份当前设置，delete 删除。含规则的项目需要本地规则管理权限。", false, func(ctx context.Context, in struct {
			Action    string         `json:"action"`
			Name      string         `json:"name"`
			Filter    displayFilters `json:"filter,omitempty"`
			WithRules bool           `json:"withRules,omitempty"`
		}) (any, error) {
			switch in.Action {
			case "save", "apply", "delete":
				if in.Filter == nil {
					in.Filter = displayFilters{}
				}
				v, err := e.workspaceCommand(workspaceRequest{ctx: ctx, Action: in.Action, Name: in.Name, Filter: in.Filter, WithRules: in.WithRules, filtersOnly: !has("localRules")})
				if err != nil {
					return nil, err
				}
				return map[string]any{"projects": v.(map[string]any)["projects"]}, nil
			default:
				return nil, errors.New("未知项目操作")
			}
		})
		addMCPTool(server, "manage_requests", "管理请求集合，不发送请求。collections 列出；request-save 用 template，env-save 用 environment；更新或 request-delete 用 id，更新环境或 env-delete 用 environmentId；request-preview 传 id 及可选 environmentId。", false, e.mcpRequests)
	}
	if has("archive") {
		addMCPTool(server, "manage_archive", "历史和收藏。status 查询策略，enable 传 enabled，policy 传 policy（mode=all/matched），list 按毫秒 [from,until) 分页并用 anchor、cursor 续页，read 传 key；favorites 列收藏，favorite 传 key 或 id 和 group（空串取消）；clean 按日期清理，必须给出 until 和 confirm=true，more=true 时沿用 anchor。", false, e.mcpArchive)
	}
}

type mcpRequestsInput struct {
	Action        string `json:"action"`
	ID            string `json:"id,omitempty"`
	EnvironmentID string `json:"environmentId,omitempty"`
	Template      *struct {
		Name   string `json:"name"`
		Group  string `json:"group"`
		Method string `json:"method"`
		URL    string `json:"url"`
	} `json:"template,omitempty"`
	Environment *struct {
		Name     string `json:"name"`
		BaseURL  string `json:"baseUrl"`
		Version  string `json:"version,omitempty"`
		Locale   string `json:"locale,omitempty"`
		Page     string `json:"page,omitempty"`
		PageSize string `json:"pageSize,omitempty"`
	} `json:"environment,omitempty"`
}

func (e *Engine) mcpRequests(ctx context.Context, in mcpRequestsInput) (any, error) {
	q := workspaceRequest{ctx: ctx, Action: in.Action, ID: in.ID, EnvironmentID: in.EnvironmentID}
	switch in.Action {
	case "collections", "request-delete", "env-delete", "request-preview":
	case "request-save":
		if t := in.Template; t != nil {
			q.Template = &requestTemplate{Name: t.Name, Group: t.Group, Method: t.Method, URL: t.URL}
		}
	case "env-save":
		if v := in.Environment; v != nil {
			q.Environment = &requestEnvironment{Name: v.Name, BaseURL: v.BaseURL, Version: v.Version, Locale: v.Locale, Page: v.Page, PageSize: v.PageSize}
		}
	default:
		return nil, errors.New("未知请求集合操作")
	}
	return e.workspaceCommand(q)
}

type mcpArchiveInput struct {
	Action    string         `json:"action"`
	Enabled   *bool          `json:"enabled,omitempty"`
	Policy    *archivePolicy `json:"policy,omitempty"`
	ID        string         `json:"id,omitempty"`
	Key       string         `json:"key,omitempty"`
	Group     *string        `json:"group,omitempty"`
	Favorites bool           `json:"favorites,omitempty"`
	From      int64          `json:"from,omitempty"`
	Until     int64          `json:"until,omitempty"`
	Search    string         `json:"search,omitempty"`
	Anchor    string         `json:"anchor,omitempty"`
	Cursor    string         `json:"cursor,omitempty"`
	Limit     int            `json:"limit,omitempty"`
	Confirm   bool           `json:"confirm,omitempty"`
}

func (e *Engine) mcpArchive(ctx context.Context, in mcpArchiveInput) (any, error) {
	q := workspaceRequest{Action: in.Action, ctx: ctx, Progressive: true}
	switch in.Action {
	case "status":
		q.Action = ""
	case "policy":
		q.Policy = in.Policy
	case "enable":
		if in.Enabled == nil {
			return nil, errors.New("请明确指定 enabled")
		}
		q.Enabled = *in.Enabled
	case "list":
		q.Search, q.Limit, q.Favorites, q.Anchor, q.Cursor = in.Search, in.Limit, in.Favorites, in.Anchor, in.Cursor
		q.From, q.Until = in.From, in.Until
		if in.Group != nil {
			q.Group = *in.Group
		}
	case "read":
		q.Key = in.Key
	case "favorites":
	case "favorite":
		if in.Group == nil {
			return nil, errors.New("请指定收藏分组或空字符串取消收藏")
		}
		q.ID, q.Key, q.Group = in.ID, in.Key, *in.Group
	case "clean":
		if !in.Confirm || in.Until <= 0 || in.Search != "" || in.Favorites || in.Group != nil || in.Key != "" || in.ID != "" || in.Cursor != "" {
			return nil, errors.New("清理只按日期范围执行，请指定 until 并明确确认")
		}
		q.From, q.Until, q.Anchor = in.From, in.Until, in.Anchor
	default:
		return nil, errors.New("未知归档操作")
	}
	v, err := e.workspaceCommand(q)
	if err != nil {
		return nil, err
	}
	switch q.Action {
	case "read":
		return e.mcpArchivedSession(v.(service.HTTPSessionDTO)), nil
	case "list":
		// Archive summaries share nested maps with the index cache.
		rows := v.(map[string]any)["rows"].([]any)
		redact := service.NewAgentRedactor(nil, false)
		for i, value := range rows {
			row := maps.Clone(value.(map[string]any))
			if request, ok := row["request"].(map[string]any); ok {
				method, _ := request["method"].(string)
				raw, _ := request["url"].(string)
				row["request"] = map[string]any{"method": method, "url": redact.URL(raw)}
			}
			rows[i] = row
		}
	case "", "enable", "policy":
		state := v.(map[string]any)
		policy := state["policy"].(archivePolicy)
		policy.Filter = mcpDisplayFilters(policy.Filter)
		state["policy"] = policy
		delete(state, "warning")
		delete(state, "projects")
	}
	return v, nil
}

// Run archived previews through the same redaction path as live traffic.
// Do not return the raw stored DTO, header byte copies, or process paths.
func (e *Engine) mcpArchivedSession(v service.HTTPSessionDTO) *service.AgentSession {
	headers := func(values map[string]string) http.Header {
		h := http.Header{}
		for k, s := range values {
			h.Set(k, s)
		}
		return h
	}
	r := v.Request
	f := &flow.Flow{ID: v.ID, Protocol: r.Protocol, Request: &flow.Request{Method: r.Method, URL: r.URL, Host: r.Host, Path: r.Path, Proto: r.HTTPVersion, Header: headers(r.Headers), Body: []byte(r.Body)}}
	f.Timing.RequestAt, _ = time.Parse(time.RFC3339Nano, r.Timestamp)
	f.Timing.DurationMs = v.Duration
	if s := v.Response; s != nil {
		f.Timing.ResponseAt, _ = time.Parse(time.RFC3339Nano, s.Timestamp)
		f.Response = &flow.Response{Status: s.Status, Proto: s.HTTPVersion, Header: headers(s.Headers), Body: []byte(s.Body)}
	}
	return e.app.Service.AgentFlow(f, service.AgentDetailOptions{})
}
