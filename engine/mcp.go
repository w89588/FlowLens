//go:build windows || (linux && fnos)

package engine

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"slices"
	"strings"
	"sync/atomic"

	"github.com/mintfog/sniffy/internal/mcp"
	"github.com/mintfog/sniffy/internal/service"
	sdk "github.com/modelcontextprotocol/go-sdk/mcp"
)

// One allowlist drives both the management screen and the live registry. New
// upstream tools, including Sniffy's independent capture profile, stay hidden.
type mcpGroup struct {
	ID          string   `json:"id"`
	Title       string   `json:"title"`
	Description string   `json:"description"`
	Tools       []string `json:"tools"`
}

var mcpGroups = []mcpGroup{
	{"read", "查看与分析", "查看脱敏会话、连接、HTTPS 诊断、断点及规则，试跑插件。", []string{
		"get_status", "search_sessions", "get_session", "read_body", "get_reference", "summarize_traffic", "compare_sessions", "get_messages", "list_rules", "get_plugins", "test_plugin",
		"get_capture_state", "list_connections", "get_https_debug", "list_breakpoints", "export_har"}},
	{"sessions", "流量会话", "切换抓包范围、编辑过滤、标星标色、导入 HAR、删除会话和清空实时列表。", []string{
		"set_capture_scope", "set_capture_filters", "mark_sessions", "import_har", "delete_session", "clear_sessions"}},
	{"https", "HTTPS 调试", "开关解密、修改域名范围、重试直通域名、移除服务器证书。", []string{
		"set_https_debug", "retry_https", "delete_server_cert"}},
	{"rules", "调试规则", "创建、修改、导入和删除 MCP 管理的规则。", []string{
		"save_rule", "delete_rule", "import_rules"}},
	{"localRules", "本地规则管理", "允许修改、启停和删除你在工作台创建的规则，也允许项目覆盖这些规则。", []string{
		"edit_local_rule"}},
	{"breakpoints", "断点", "管理断点，编辑、放行、延长或中止暂停的请求和响应。", []string{
		"save_breakpoint", "delete_breakpoint", "set_global_breakpoints", "resolve_breakpoint"}},
	{"plugins", "插件", "创建、编辑、启停和删除插件，清理日志。启用的代码可读写调试流量，修改手装插件还需客户端支持确认。", []string{
		"save_plugin", "delete_plugin", "clear_plugin_logs"}},
	{"workspace", "项目与请求模板", "管理抓包项目、请求集合、环境变量，预览请求。含规则的项目还需本地规则管理权限。", []string{
		"manage_capture_project", "manage_requests"}},
	{"archive", "历史与收藏", "查询脱敏历史、管理归档策略和收藏分组、按日期清理。", []string{
		"manage_archive"}},
	{"network", "发送与重放", "通过构造器发出真实网络请求或重放会话，可能改变目标服务数据。", []string{
		"send_request"}},
}

type mcpState struct {
	atomic.Pointer[mcpSession]
	calls mcpCalls
}

type mcpSession struct {
	key, revision, mode string
	permissions         []string
	handler             http.Handler
	cancel              context.CancelFunc
}

func init() {
	reportActions["/flowlens/mcp"] = "调整工具访问"
	reportActions["/flowlens/mcp/permissions"] = "调整 MCP 权限"
}

func (e *Engine) closeMCP() { e.replaceMCP(nil) }

func (e *Engine) mcpStatus(status map[string]any, remote bool) {
	s := e.mcp.Load()
	status["mcp"] = s != nil
	if !remote {
		status["mcpWrite"] = s != nil && len(s.permissions) > 0
	}
}

// Only the exact transport path accepts the independent MCP credential.
func (e *Engine) serveMCP(w http.ResponseWriter, r *http.Request) bool {
	if r.URL.Path != "/mcp" {
		return false
	}
	s := e.mcp.Load()
	if s == nil || !eq(r.Header.Get("Authorization"), "Bearer "+s.key) {
		http.Error(w, "disabled", http.StatusForbidden)
		return true
	}
	s.handler.ServeHTTP(w, r)
	return true
}

// Called after local authorization and the paired-device permission check.
func (e *Engine) manageMCP(w http.ResponseWriter, r *http.Request) bool {
	if e.mcpCallAPI(w, r) {
		return true
	}
	if r.URL.Path == "/flowlens/mcp/permissions" && r.Method == http.MethodPost {
		e.updateMCPPermissions(w, r)
		return true
	}
	if r.URL.Path != "/flowlens/mcp" {
		return false
	}
	var cmd struct{ Enabled bool }
	switch r.Method {
	case http.MethodGet:
	case http.MethodPost:
		if err := json.NewDecoder(r.Body).Decode(&cmd); err != nil && err != io.EOF {
			send(w, nil, err)
			return true
		}
	default:
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return true
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if r.Method == http.MethodPost {
		if !cmd.Enabled {
			e.closeMCP()
		} else if e.mcp.Load() == nil {
			e.replaceMCP(e.newMCP(token(), []string{}, "read"))
		}
		e.logAction(r.URL.Path, nil)
	}
	send(w, e.mcpConnection(), nil)
	return true
}

// Keep the credential stable for connected clients, but never mutate a live
// registry. A stale HTTP request cannot acquire a new set of permissions.
func (e *Engine) newMCP(key string, permissions []string, mode string) *mcpSession {
	ctx, cancel := context.WithCancel(e.lifecycle)
	session := &mcpSession{mode: mode, key: key, revision: token(), permissions: permissions, cancel: cancel}
	has := func(group string) bool { return group == "read" || slices.Contains(permissions, group) }
	allowed := map[string]bool{}
	for _, group := range mcpGroups {
		if has(group.ID) {
			for _, name := range group.Tools {
				allowed[name] = true
			}
		}
	}
	s := e.app.NewMCP(mcp.Access{Modify: has("rules") || has("plugins"), Network: has("network")})
	for _, tool := range s.Catalog().Tools {
		if !allowed[tool.Name] || tool.Name == "get_status" {
			s.SDK().RemoveTools(tool.Name)
		}
	}
	e.registerCaptureTools(s.SDK(), has)
	e.registerDebugTools(s.SDK(), has)
	e.registerWorkspaceTools(s.SDK(), has)
	s.SDK().AddReceivingMiddleware(func(next sdk.MethodHandler) sdk.MethodHandler {
		return func(call context.Context, method string, req sdk.Request) (result sdk.Result, err error) {
			if e.mcp.Load() != session || ctx.Err() != nil {
				return nil, errors.New("本机 MCP 权限已变更，请刷新工具列表")
			}
			if r, ok := req.(*sdk.CallToolRequest); ok {
				if r.Params == nil {
					return nil, errors.New("缺少工具参数")
				}
				record := newMCPRecord(session.mode, r.Params.Name, r.Params.Arguments)
				defer func() { e.mcp.calls.finish(record, result, err) }()
				if !allowed[r.Params.Name] {
					record.Status = "未授权"
					return nil, errors.New("本机 MCP 未开放此工具")
				}
				if record.Write && session.mode == "ask" {
					if err := e.awaitMCP(call, ctx, session, record); err != nil {
						return nil, err
					}
				}
				if record.Write && (session.mode == "ask" || session.mode == "full") {
					call = mcp.WithLocalApproval(call)
				}
				// Sniffy's modify tier accepts any rule ID. Keep hand-written
				// rules exclusively behind the edit_local_rule grant.
				if r.Params.Name == "save_rule" || r.Params.Name == "delete_rule" {
					var target mcpID
					if json.Unmarshal(r.Params.Arguments, &target) != nil {
						return nil, errors.New("规则参数无效")
					}
					if target.ID != "" {
						rule, found := e.app.Service.Rule(target.ID)
						if !found {
							return nil, service.ErrRuleNotFound
						}
						if !service.IsAgentSource(rule.CreatedBy) && !strings.HasPrefix(rule.CreatedBy, service.RuleImportSourcePrefix) {
							return nil, errors.New("手动创建的规则需要本地规则管理权限，请使用 edit_local_rule")
						}
					}
				}
			}
			call, done := context.WithCancel(call)
			defer done()
			stop := context.AfterFunc(ctx, done)
			defer stop()
			if e.mcp.Load() != session || ctx.Err() != nil || call.Err() != nil {
				return nil, errors.New("MCP 调用已取消")
			}
			return next(call, method, req)
		}
	})
	session.handler = s.HTTPHandler()
	return session
}

func (e *Engine) replaceMCP(next *mcpSession) {
	if old := e.mcp.Swap(next); old != nil {
		old.cancel()
	}
}

// The management endpoint is only reachable with the local app credential.
// Neither the MCP credential nor paired devices can grant permissions.
func (e *Engine) mcpConnection() map[string]any {
	if s := e.mcp.Load(); s != nil {
		return map[string]any{"enabled": true, "url": "http://" + e.addr + "/mcp", "token": s.key,
			"mode": s.mode, "revision": s.revision, "permissions": s.permissions, "groups": mcpGroups}
	}
	return map[string]any{"enabled": false}
}

func (e *Engine) updateMCPPermissions(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Mode        string
		Revision    string   `json:"revision"`
		Permissions []string `json:"permissions"`
	}
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 8192))
	dec.DisallowUnknownFields()
	if dec.Decode(&in) != nil || dec.Decode(&struct{}{}) != io.EOF || (in.Mode == "") == (in.Permissions == nil) {
		send(w, nil, errors.New("权限设置格式错误"))
		return
	}
	switch in.Mode {
	case "read":
	case "ask", "full":
		for _, g := range mcpGroups {
			if g.ID != "read" {
				in.Permissions = append(in.Permissions, g.ID)
			}
		}
	case "": // Legacy local clients send explicit grants.
		in.Mode = "read"
		if len(in.Permissions) > 0 {
			in.Mode = "custom"
		}
	default:
		send(w, nil, errors.New("未知的 MCP 权限模式"))
		return
	}
	ordered := []string{}
	for _, group := range mcpGroups {
		if group.ID != "read" && slices.Contains(in.Permissions, group.ID) {
			ordered = append(ordered, group.ID)
		}
	}
	if len(ordered) != len(in.Permissions) {
		send(w, nil, errors.New("包含未知或重复权限"))
		return
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	s := e.mcp.Load()
	if s == nil || !eq(in.Revision, s.revision) {
		send(w, nil, errors.New("本机 MCP 状态已变更，请刷新后重试"))
		return
	}
	if s.mode != in.Mode || !slices.Equal(ordered, s.permissions) {
		e.replaceMCP(e.newMCP(s.key, ordered, in.Mode))
		e.logAction("/flowlens/mcp/permissions", nil)
	}
	send(w, e.mcpConnection(), nil)
}

func addMCPTool[T any](server *sdk.Server, name, description string, read bool, run func(context.Context, T) (any, error)) {
	tool := &sdk.Tool{Name: name, Description: description, Annotations: &sdk.ToolAnnotations{ReadOnlyHint: read, OpenWorldHint: new(false)}}
	sdk.AddTool(server, tool, func(ctx context.Context, _ *sdk.CallToolRequest, in T) (*sdk.CallToolResult, any, error) {
		if err := ctx.Err(); err != nil {
			return nil, nil, err
		}
		out, err := run(ctx, in)
		return nil, out, err
	})
}
