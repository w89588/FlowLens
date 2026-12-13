package engine

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"strings"

	"github.com/mintfog/sniffy/internal/service"
	sdk "github.com/modelcontextprotocol/go-sdk/mcp"
)

type mcpID struct {
	ID string `json:"id"`
}
type mcpConfirm struct {
	Confirm bool `json:"confirm"`
}
type mcpScope struct {
	Mode  string   `json:"mode" jsonschema:"off, scope or all"`
	Apps  []string `json:"apps,omitempty"`
	Hosts []string `json:"hosts,omitempty"`
}

func (e *Engine) clearSessions() {
	e.marks.rows = nil
	e.marks.revision++
	e.history.clear()
	e.health.clearRecent()
	e.timings.clear()
	e.clearDiagnostics()
	e.app.Service.ClearSessions()
}

func mcpDisplayFilters(filter displayFilters) displayFilters {
	redact := service.NewAgentRedactor(nil, false)
	out := displayFilters{}
	for k, values := range filter {
		out[k] = make([]string, len(values))
		for i, v := range values {
			out[k][i] = redact.URL(v)
		}
	}
	return out
}

func (e *Engine) registerCaptureTools(server *sdk.Server, has func(string) bool) {
	svc := e.app.Service
	// Sniffy's standalone proxy and MCP tiers do not describe FlowLens.
	addMCPTool(server, "get_status", "查看 FlowLens 实际端口、代理入口、抓包和解密状态、会话计数与当前 MCP 授权。", true, func(_ context.Context, _ struct{}) (any, error) {
		permissions := []string{}
		for _, group := range mcpGroups {
			if has(group.ID) {
				permissions = append(permissions, group.ID)
			}
		}
		e.mu.Lock()
		defer e.mu.Unlock()
		mode := e.capture.Load().Mode
		return map[string]any{"app": "FlowLens", "version": Version, "port": e.proxyPort.Load(), "system": e.platform.system,
			"tun": e.tunActive(), "capture": mode, "decrypt": e.https.Enabled && mode != "off", "sessions": svc.SessionCounts(),
			"permissions": permissions, "redacted": true}, nil
	})
	addMCPTool(server, "get_capture_state", "查看 FlowLens 当前抓包开关、监听端口、范围、显示过滤和项目概况。", true, func(ctx context.Context, _ struct{}) (any, error) {
		e.mu.Lock()
		filter, err := e.readCaptureFilters()
		current := *e.capture.Load()
		e.mu.Unlock()
		if err != nil {
			return nil, errors.New("无法读取过滤设置")
		}
		current.ProfileID = ""
		state, err := e.workspaceCommand(workspaceRequest{ctx: ctx})
		if err != nil {
			return nil, err
		}
		status := state.(map[string]any)
		// A saved archive policy may itself contain private paths.
		delete(status, "policy")
		delete(status, "warning")
		return map[string]any{"port": e.proxyPort.Load(), "capture": current, "filter": mcpDisplayFilters(filter), "workspace": status}, nil
	})
	addMCPTool(server, "list_connections", "最近的连接及 TLS 结果，可按会话 ID 查询分段耗时。limit 默认 100，最多 500。", true, func(_ context.Context, in struct {
		Limit int    `json:"limit,omitempty"`
		Flow  string `json:"flow,omitempty"`
	}) (any, error) {
		if in.Limit == 0 {
			in.Limit = 100
		}
		if in.Limit < 1 || in.Limit > 500 {
			return nil, errors.New("limit 必须在 1 至 500 之间")
		}
		rows := []map[string]any{}
		for _, v := range e.annotateTLS(e.history.list(500)) {
			if in.Flow != "" && in.Flow != v.Flow {
				continue
			}
			rows = append(rows, map[string]any{"id": v.ID, "flow": v.Flow, "host": v.Host, "ip": v.IP, "process": v.Process,
				"protocol": v.Protocol, "at": v.At, "capture": v.Capture, "tls": v.TLS, "failed": v.Error != ""})
			if len(rows) >= in.Limit {
				break
			}
		}
		result := map[string]any{"rows": rows}
		if in.Flow != "" {
			result["timing"] = e.timings.snapshot(in.Flow)
		}
		return result, nil
	})
	addMCPTool(server, "export_har", "按 1 至 50 个实时会话 ID 导出脱敏 HAR 文本，省略正文、客户端信息和消息内容。", true, e.mcpExportHAR)
	if !has("sessions") {
		return
	}
	addMCPTool(server, "mark_sessions", "标记实时 HTTP 会话。传 ids、starred 和/或 color（green、blue、red、none 清色）。空参数只列出已有标记。", false, e.updateSessionMarks)
	addMCPTool(server, "set_capture_scope", "替换抓包范围。scope 指定 apps 或 hosts，off 暂停，all 全部。HTTPS 已启用时开始抓包或改范围还需 HTTPS 权限。", false, func(ctx context.Context, in mcpScope) (any, error) {
		if len(in.Apps)+len(in.Hosts) > 512 {
			return nil, errors.New("抓包范围过大")
		}
		for _, group := range [][]string{in.Apps, in.Hosts} {
			for _, v := range group {
				if strings.TrimSpace(v) == "" || len(v) > 1024 || strings.ContainsAny(v, "\r\n\x00") {
					return nil, errors.New("抓包范围无效")
				}
			}
		}
		e.mu.Lock()
		defer e.mu.Unlock()
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		if e.https.Enabled && in.Mode != "off" && !has("https") {
			return nil, errors.New("当前启用了解密，需要同时授权 HTTPS 调试")
		}
		c := Capture{Mode: in.Mode, Apps: in.Apps, Hosts: in.Hosts}
		return c, e.setCapture(c)
	})
	addMCPTool(server, "set_capture_filters", "替换显示过滤，不改变抓包范围。filter 含 apps、hosts、methods、statuses、paths 及对应 excludeApps 等字符串数组。{} 清空。", false, func(ctx context.Context, in struct {
		Filter displayFilters `json:"filter"`
	}) (any, error) {
		raw, _ := json.Marshal(in.Filter)
		if len(raw) > 512<<10 || service.HasRedactedValue(string(raw)) {
			return nil, errors.New("过滤设置过大或含脱敏占位符")
		}
		filter, err := parseFilters(bytes.NewReader(raw))
		if err != nil {
			return nil, err
		}
		e.mu.Lock()
		defer e.mu.Unlock()
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		return map[string]bool{"saved": true}, e.storePreference(filtersFile, filter)
	})
	addMCPTool(server, "import_har", "从 har 字符串导入 HAR 或 FlowLens 会话归档，不读取本机文件。", false, func(_ context.Context, in struct {
		HAR string `json:"har"`
	}) (any, error) {
		if len(in.HAR) > 2<<20 {
			return nil, errors.New("导入内容超过 2 MiB")
		}
		return svc.ImportSessionArchive(strings.NewReader(in.HAR))
	})
	addMCPTool(server, "delete_session", "按 ID 删除单个实时 HTTP 会话，不清理已保存的历史。", false, func(ctx context.Context, in mcpID) (any, error) {
		e.mu.Lock()
		defer e.mu.Unlock()
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		if _, ok := svc.SessionMetadata(in.ID); !ok {
			return nil, errors.New("会话不存在")
		}
		svc.DeleteSession(in.ID)
		delete(e.marks.rows, in.ID)
		e.marks.revision++
		return map[string]string{"deleted": in.ID}, nil
	})
	addMCPTool(server, "clear_sessions", "清空实时会话、连接历史、耗时和 TLS 诊断。保留历史归档。经用户确认后传 confirm=true。", false, func(ctx context.Context, in mcpConfirm) (any, error) {
		if !in.Confirm {
			return nil, errors.New("请确认清空实时会话")
		}
		e.mu.Lock()
		defer e.mu.Unlock()
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		e.clearSessions()
		return map[string]bool{"cleared": true}, nil
	})
}

type mcpHARInput struct {
	IDs []string `json:"ids"`
}
type mcpHARBuffer struct{ b bytes.Buffer }

func (b *mcpHARBuffer) Write(p []byte) (int, error) {
	if b.b.Len()+len(p) > 1<<20 {
		return 0, errors.New("HAR 超过 1 MiB，请减少选择的会话")
	}
	return b.b.Write(p)
}
func (e *Engine) mcpExportHAR(ctx context.Context, in mcpHARInput) (any, error) {
	if len(in.IDs) < 1 || len(in.IDs) > 50 {
		return nil, errors.New("请选择 1 至 50 个会话")
	}
	for _, id := range in.IDs {
		if _, ok := e.app.Service.SessionMetadata(id); !ok {
			return nil, errors.New("所选会话已过期")
		}
	}
	var out mcpHARBuffer
	stats, err := e.app.Service.WriteSessionArchive(ctx, &out, in.IDs, service.ArchiveOptions{
		Sanitize: service.SanitizeOptions{Redact: true, OmitBodies: true, OmitClientInfo: true},
	})
	if err != nil {
		return nil, err
	}
	return map[string]any{"har": out.b.String(), "stats": stats}, nil
}
