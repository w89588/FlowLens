//go:build windows || (linux && fnos)

package engine

import (
	"context"
	"encoding/json"
	"errors"
	"net/url"
	"strings"

	"github.com/mintfog/sniffy/internal/flow"
	"github.com/mintfog/sniffy/internal/pipeline"
	"github.com/mintfog/sniffy/internal/service"
	sdk "github.com/modelcontextprotocol/go-sdk/mcp"
)

func (e *Engine) registerDebugTools(server *sdk.Server, has func(string) bool) {
	svc := e.app.Service
	bp := e.app.Pipeline.Breakpoints()
	if has("plugins") {
		addMCPTool(server, "clear_plugin_logs", "按插件 id 清空该插件的运行日志。", false, func(_ context.Context, in mcpID) (any, error) {
			if e.app.Plugins == nil {
				return nil, errors.New("插件管理不可用")
			}
			return map[string]string{"cleared": in.ID}, e.app.Plugins.ClearPluginLogs(in.ID)
		})
	}
	addMCPTool(server, "get_https_debug", "查看 HTTPS 解密设置、CA 信任状态、服务器证书指纹、自动直通和近期 TLS 诊断。", true, func(_ context.Context, _ struct{}) (any, error) {
		e.mu.Lock()
		settings := e.https
		e.mu.Unlock()
		ca, err := e.caStatus()
		if err != nil {
			return nil, err
		}
		return map[string]any{"settings": settings, "ca": ca, "certs": svc.ServerCerts(), "bypass": svc.DecryptBypass(), "diagnostics": e.diagnosticsList()}, nil
	})
	if has("https") {
		addMCPTool(server, "set_https_debug", "替换 HTTPS 调试范围，仅用于已获授权的流量。mode 可选 allow 白名单、deny 排除或 all 全部；allow 和 deny 为域名数组。不安装证书。", false, func(ctx context.Context, in HTTPSSettings) (any, error) {
			return e.saveHTTPS(ctx, in)
		})
		addMCPTool(server, "retry_https", "从自动直通名单移除一个 host，或明确传 all=true 清除名单。", false, func(_ context.Context, in struct {
			Host string `json:"host,omitempty"`
			All  bool   `json:"all,omitempty"`
		}) (any, error) {
			if in.All == (strings.TrimSpace(in.Host) != "") {
				return nil, errors.New("请指定单个 host 或 all=true")
			}
			if in.All {
				svc.ClearDecryptBypass()
			} else if err := svc.ForgetDecryptBypass(in.Host); err != nil {
				return nil, err
			}
			return map[string]any{"bypass": svc.DecryptBypass()}, nil
		})
		addMCPTool(server, "delete_server_cert", "按 get_https_debug 中的 SHA-256 指纹移除内存中的服务器证书。需 confirm=true。", false, func(_ context.Context, in struct {
			ID      string `json:"id"`
			Confirm bool   `json:"confirm"`
		}) (any, error) {
			if !in.Confirm {
				return nil, errors.New("请确认移除证书")
			}
			for _, cert := range svc.ServerCerts() {
				if cert.ID == in.ID {
					svc.DeleteServerCert(in.ID)
					return map[string]string{"removed": in.ID}, nil
				}
			}
			return nil, errors.New("找不到服务器证书")
		})
	}
	if has("localRules") {
		addMCPTool(server, "edit_local_rule", "按 id 修改工作台手动创建的永久规则。action=update 只修改给定字段（conditions 和 actions 沿用工作台 JSON），启停传 enabled；delete 需 confirm=true。MCP 创建的规则用 save_rule 和 delete_rule。", false, e.mcpEditLocalRule)
	}
	addMCPTool(server, "list_breakpoints", "列出全局和 URL 断点及暂停队列。提供 id 可查看对应暂停报文的脱敏详情。", true, func(_ context.Context, in struct {
		ID string `json:"id,omitempty"`
	}) (any, error) {
		req, resp := bp.GlobalBreak()
		rules := bp.ListRules()
		redact := service.NewAgentRedactor(nil, false)
		for _, r := range rules {
			r.URL = redact.URL(r.URL)
		}
		paused := []map[string]any{}
		for _, p := range bp.List() {
			if in.ID != "" && in.ID != p.ID {
				continue
			}
			item := map[string]any{"id": p.ID, "phase": p.PausedAt, "until": p.PausedUntil}
			if p.Request != nil {
				item["url"] = redact.URL(p.Request.URL)
				item["method"] = p.Request.Method
				if in.ID != "" {
					item["detail"] = svc.AgentFlow(p.Flow, service.AgentDetailOptions{})
				}
			}
			paused = append(paused, item)
		}
		return map[string]any{"onRequest": req, "onResponse": resp, "rules": rules, "paused": paused}, nil
	})
	if !has("breakpoints") {
		return
	}
	addMCPTool(server, "set_global_breakpoints", "设置全局请求和响应断点，均传 false 关闭全局断点。", false, func(_ context.Context, in struct {
		OnRequest  bool `json:"onRequest"`
		OnResponse bool `json:"onResponse"`
	}) (any, error) {
		bp.SetGlobalBreak(in.OnRequest, in.OnResponse)
		return in, nil
	})
	addMCPTool(server, "save_breakpoint", "新建或按 id 修改 URL 断点。新建时指定 url 和至少一个暂停阶段，默认启用。match 仅新建时设置：默认子串或 * 通配，也可为 host 或 path。只传 id 和 enabled 可启停。", false, e.mcpSaveBreakpoint)
	addMCPTool(server, "delete_breakpoint", "按 id 删除 URL 断点规则。", false, func(_ context.Context, in mcpID) (any, error) {
		if !bp.DeleteRule(in.ID) {
			return nil, errors.New("断点规则不存在")
		}
		return map[string]string{"deleted": in.ID}, nil
	})
	addMCPTool(server, "resolve_breakpoint", "按暂停会话 id 和 phase (request/response) 处理断点。action 为 extend、abort 或 resume。仅 resume 可携带对应阶段的 edit，未提供的字段保持不变；headers 是完整的有序 [名称,值] 数组，只允许同源 URL。", false, e.mcpResolveBreakpoint)
}

type mcpLocalRule struct {
	ID          string                       `json:"id"`
	Action      string                       `json:"action"`
	Confirm     bool                         `json:"confirm,omitempty"`
	Name        *string                      `json:"name,omitempty"`
	Description *string                      `json:"description,omitempty"`
	Enabled     *bool                        `json:"enabled,omitempty"`
	Priority    *int                         `json:"priority,omitempty"`
	Logic       *string                      `json:"logicOperator,omitempty"`
	Conditions  []service.InterceptCondition `json:"conditions,omitempty"`
	Actions     []service.InterceptAction    `json:"actions,omitempty"`
}

func (e *Engine) mcpEditLocalRule(_ context.Context, in mcpLocalRule) (any, error) {
	svc := e.app.Service
	old, ok := svc.Rule(in.ID)
	if !ok || old.CreatedBy != "" || old.ExpiresAt != "" {
		return nil, errors.New("找不到手动创建的永久规则")
	}
	if in.Action == "delete" && in.Confirm {
		svc.DeleteRule(in.ID)
		return map[string]string{"deleted": in.ID}, nil
	}
	if in.Action != "update" {
		return nil, errors.New("请使用 update，或使用 delete 并确认删除")
	}
	raw, _ := json.Marshal(in)
	if service.HasRedactedValue(string(raw)) {
		return nil, errors.New("不能写回脱敏占位符，请省略无需修改的字段")
	}
	updated, err := svc.UpdateAgentRule(in.ID, func(r *service.InterceptRule) {
		if in.Name != nil {
			r.Name = *in.Name
		}
		if in.Description != nil {
			r.Description = *in.Description
		}
		if in.Enabled != nil {
			r.Enabled = *in.Enabled
		}
		if in.Priority != nil {
			r.Priority = *in.Priority
		}
		if in.Logic != nil {
			r.LogicOperator = *in.Logic
		}
		if in.Conditions != nil {
			r.Conditions = in.Conditions
		}
		if in.Actions != nil {
			r.Actions = in.Actions
		}
	}, service.AgentRuleWrite{})
	if err != nil {
		return nil, err
	}
	return service.NewAgentRedactor(nil, false).Rule(updated), nil
}

type mcpBreakRule struct {
	ID         string `json:"id,omitempty"`
	URL        string `json:"url,omitempty"`
	Match      string `json:"match,omitempty"`
	OnRequest  *bool  `json:"onRequest,omitempty"`
	OnResponse *bool  `json:"onResponse,omitempty"`
	Enabled    *bool  `json:"enabled,omitempty"`
}

func (e *Engine) mcpSaveBreakpoint(_ context.Context, in mcpBreakRule) (any, error) {
	bp := e.app.Pipeline.Breakpoints()
	in.URL = strings.TrimSpace(in.URL)
	if len(in.URL) > 8192 || strings.ContainsAny(in.URL, "\r\n\x00") || service.HasRedactedValue(in.URL) {
		return nil, errors.New("无效断点 URL")
	}
	next := pipeline.BreakRule{Enabled: true}
	if in.ID != "" {
		for _, v := range bp.ListRules() {
			if v.ID == in.ID {
				next = *v
				break
			}
		}
		if next.ID == "" || in.Match != "" && in.Match != next.Match {
			return nil, errors.New("断点不存在或试图修改匹配方式")
		}
	}
	if in.URL != "" {
		next.URL = in.URL
	}
	if in.OnRequest != nil {
		next.OnRequest = *in.OnRequest
	}
	if in.OnResponse != nil {
		next.OnResponse = *in.OnResponse
	}
	if in.Enabled != nil {
		next.Enabled = *in.Enabled
	}
	if next.URL == "" || !next.OnRequest && !next.OnResponse {
		return nil, errors.New("请设置断点 URL 和暂停阶段")
	}
	var saved *pipeline.BreakRule
	if in.ID == "" {
		v, err := bp.AddRuleWithMatch(next.URL, in.Match, next.OnRequest, next.OnResponse, next.Enabled)
		if err != nil {
			return nil, err
		}
		saved = v
	} else {
		var ok bool
		if in.URL == "" && in.OnRequest == nil && in.OnResponse == nil && in.Enabled != nil {
			saved, ok = bp.ToggleRule(in.ID, *in.Enabled)
		} else {
			saved, ok = bp.UpdateRuleFields(in.ID, in.URL, next.OnRequest, next.OnResponse, in.Enabled)
		}
		if !ok {
			return nil, errors.New("断点已删除")
		}
	}
	saved.URL = service.NewAgentRedactor(nil, false).URL(saved.URL)
	return saved, nil
}

type mcpResolve struct {
	ID     string                   `json:"id"`
	Phase  string                   `json:"phase"`
	Action string                   `json:"action"`
	Edit   *pipeline.BreakpointEdit `json:"edit,omitempty"`
}

func (e *Engine) mcpResolveBreakpoint(_ context.Context, in mcpResolve) (any, error) {
	bp := e.app.Pipeline.Breakpoints()
	var paused *pipeline.BreakpointFlow
	for _, p := range bp.List() {
		if p.ID == in.ID && string(p.PausedAt) == in.Phase {
			paused = p
			break
		}
	}
	if paused == nil {
		return nil, errors.New("该阶段没有暂停中的会话")
	}
	if ed := in.Edit; ed != nil {
		raw, _ := json.Marshal(ed)
		if in.Action != "resume" || service.HasRedactedValue(string(raw)) ||
			(ed.Request != nil) != (paused.PausedAt == flow.PhaseRequest) || (ed.Response != nil) != (paused.PausedAt == flow.PhaseResponse) {
			return nil, errors.New("只能在放行时编辑当前暂停的一侧，不能写回脱敏占位符")
		}
		if r := ed.Request; r != nil {
			if paused.Request == nil {
				return nil, errors.New("无可编辑的请求")
			}
			if r.URL != nil {
				before, e1 := url.Parse(paused.Request.URL)
				after, e2 := url.Parse(*r.URL)
				if e1 != nil || e2 != nil || after.User != nil || !strings.EqualFold(before.Scheme, after.Scheme) || !strings.EqualFold(before.Host, after.Host) {
					return nil, errors.New("断点不允许跨源重定向")
				}
			}
			for _, h := range r.Headers {
				if strings.EqualFold(h[0], "host") && !strings.EqualFold(h[1], paused.Request.Host) {
					return nil, errors.New("不允许更改 Host")
				}
			}
			if len(r.HeadersB64) > 0 {
				return nil, errors.New("请使用文本请求头")
			}
		}
	}
	result := map[string]string{"id": in.ID, "action": in.Action}
	switch in.Action {
	case "resume":
		return result, bp.Resume(in.ID, in.Edit)
	case "abort":
		return result, bp.Abort(in.ID)
	case "extend":
		if until, ok := bp.Extend(in.ID); ok {
			return map[string]any{"id": in.ID, "until": until}, nil
		}
		return nil, errors.New("断点已过期")
	}
	return nil, errors.New("请选择 resume、abort 或 extend")
}
