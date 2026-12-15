//go:build windows || (linux && fnos)

package engine

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"slices"
	"sync"
	"time"

	sdk "github.com/modelcontextprotocol/go-sdk/mcp"
)

type mcpRecord struct {
	Tool, Group, Mode, Status, Details, Decision string
	Write                                        bool
	Started, Duration                            int64
}

type mcpPending struct {
	mcpRecord
	ID      string
	Until   int64
	session *mcpSession
	answer  chan bool
}

type mcpCalls struct {
	sync.Mutex
	queue   []*mcpPending
	history []mcpRecord
}

// Store only a bounded summary. Never retain raw requests, responses or errors.
func newMCPRecord(mode, tool string, args []byte) *mcpRecord {
	r := &mcpRecord{Tool: "未知工具", Mode: mode, Started: time.Now().UnixMilli(), Write: true}
	for _, g := range mcpGroups {
		if slices.Contains(g.Tools, tool) {
			r.Tool = tool
			r.Group = g.Title
			r.Write = g.ID != "read"
			break
		}
	}
	var action struct{ Action string }
	if json.Unmarshal(args, &action) == nil {
		if (tool == "manage_archive" && slices.Contains([]string{"status", "list", "read", "favorites"}, action.Action)) ||
			(tool == "manage_requests" && slices.Contains([]string{"collections", "request-preview"}, action.Action)) {
			r.Write = false
		}
	}
	var fields map[string]json.RawMessage
	summary := map[string]any{}
	if json.Unmarshal(args, &fields) == nil {
		for k, v := range fields {
			switch k {
			case "id", "action", "method", "enabled", "scope", "mode", "confirm", "withRules", "until", "limit", "count", "type", "stage", "name", "host", "domain", "port", "url", "group", "direction", "status", "ids":
				var x any
				if json.Unmarshal(v, &x) != nil {
					continue
				}
				switch a := x.(type) {
				case bool, float64:
					summary[k] = a
				case string:
					if k == "url" {
						u, err := url.Parse(a)
						if err != nil || u.Host == "" {
							continue
						}
						a = u.Scheme + "://" + u.Host + u.EscapedPath()
					}
					if len(a) > 160 {
						a = a[:160] + "…"
					}
					summary[k] = a
				case []any:
					summary[k] = fmt.Sprintf("%d 项", len(a))
				}
			default:
				if len(k) < 40 && len(summary) < 32 {
					summary[k] = fmt.Sprintf("已隐藏 · %d 字节", len(v))
				}
			}
		}
	}
	b, _ := json.MarshalIndent(summary, "", "  ")
	r.Details = string(b)
	return r
}

func (c *mcpCalls) finish(r *mcpRecord, result sdk.Result, err error) {
	if r.Status == "" {
		r.Status = "成功"
		output, ok := result.(*sdk.CallToolResult)
		if err != nil || !ok || output == nil || output.IsError {
			r.Status = "失败"
		}
	}
	r.Duration = time.Now().UnixMilli() - r.Started
	c.Lock()
	defer c.Unlock()
	if len(c.history) >= 300 {
		c.history = slices.Delete(c.history, 0, 1)
	}
	c.history = append(c.history, *r)
}

func (e *Engine) awaitMCP(call, sessionCtx context.Context, s *mcpSession, r *mcpRecord) error {
	c := &e.mcp.calls
	deadline := time.Now().Add(time.Minute)
	p := &mcpPending{mcpRecord: *r, ID: token(), Until: deadline.UnixMilli(), session: s, answer: make(chan bool, 1)}
	c.Lock()
	if len(c.queue) >= 12 {
		c.Unlock()
		r.Status = "队列已满"
		return errors.New("待确认的 MCP 调用过多")
	}
	c.queue = append(c.queue, p)
	c.Unlock()
	defer func() {
		c.Lock()
		defer c.Unlock()
		if i := slices.Index(c.queue, p); i >= 0 {
			c.queue = slices.Delete(c.queue, i, i+1)
		}
	}()
	select {
	case <-call.Done():
		r.Status = "已取消"
	case <-sessionCtx.Done():
		r.Status = "已撤销"
	case <-time.After(time.Until(deadline)):
		r.Status = "已超时"
	case allow := <-p.answer:
		if !time.Now().Before(deadline) {
			r.Status = "已超时"
			break
		}
		if !allow {
			r.Status = "已拒绝"
			break
		}
		r.Decision = "已允许"
		return nil
	}
	return errors.New("MCP 写入" + r.Status)
}

// Only the local desktop management credential can inspect and resolve calls.
func (e *Engine) mcpCallAPI(w http.ResponseWriter, r *http.Request) bool {
	c := &e.mcp.calls
	switch r.URL.Path {
	case "/flowlens/mcp/history":
		if r.Method != http.MethodGet {
			break
		}
		c.Lock()
		items := append([]mcpRecord{}, c.history...)
		c.Unlock()
		slices.Reverse(items)
		send(w, map[string]any{"items": items}, nil)
		return true
	case "/flowlens/mcp/pending":
		if r.Method != http.MethodGet {
			break
		}
		c.Lock()
		var p *mcpPending
		for _, item := range c.queue {
			if item.session == e.mcp.Load() && item.Until > time.Now().UnixMilli() {
				p = item
				break
			}
		}
		c.Unlock()
		send(w, map[string]any{"request": p}, nil)
		return true
	case "/flowlens/mcp/decision":
		if r.Method != http.MethodPost {
			break
		}
		var d struct {
			ID    string
			Allow *bool
		}
		dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024))
		dec.DisallowUnknownFields()
		if dec.Decode(&d) != nil || dec.Decode(&struct{}{}) != io.EOF || d.Allow == nil {
			send(w, nil, errors.New("确认参数无效"))
			return true
		}
		c.Lock()
		accepted := false
		for i, p := range c.queue {
			if eq(d.ID, p.ID) && p.session == e.mcp.Load() && time.Now().UnixMilli() < p.Until {
				c.queue = slices.Delete(c.queue, i, i+1)
				p.answer <- *d.Allow
				accepted = true
				break
			}
		}
		c.Unlock()
		if !accepted {
			send(w, nil, errors.New("请求已失效"))
			return true
		}
		send(w, map[string]any{"accepted": true}, nil)
		return true
	default:
		return false
	}
	http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
	return true
}
