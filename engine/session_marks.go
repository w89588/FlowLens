package engine

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"maps"
	"net/http"
)

// Marks have the lifetime of the local live sessions. Archived favorites
// remain separate and never implicitly opt a user into saving traffic.
type sessionMarks struct {
	revision uint64
	rows     map[string]sessionMark
}
type sessionMark struct {
	Starred bool   `json:"starred"`
	Color   string `json:"color,omitempty"`
}
type markInput struct {
	IDs     []string `json:"ids,omitempty"`
	Starred *bool    `json:"starred,omitempty"`
	Color   string   `json:"color,omitempty"`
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

func (e *Engine) sessionMarksAPI(w http.ResponseWriter, r *http.Request) {
	var in markInput
	switch r.Method {
	case http.MethodGet:
	case http.MethodPost:
		dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 128<<10))
		dec.DisallowUnknownFields()
		if dec.Decode(&in) != nil || dec.Decode(&struct{}{}) != io.EOF {
			send(w, nil, errors.New("标记格式无效"))
			return
		}
	default:
		http.Error(w, "method not allowed", 405)
		return
	}
	out, err := e.updateSessionMarks(r.Context(), in)
	send(w, out, err)
}
func (e *Engine) updateSessionMarks(ctx context.Context, in markInput) (any, error) {
	switch in.Color {
	case "", "none", "green", "blue", "red":
	default:
		return nil, errors.New("标色必须为 green、blue、red 或 none")
	}
	if (in.Color != "" || in.Starred != nil) != (len(in.IDs) > 0) || len(in.IDs) > 500 {
		return nil, errors.New("请提供 1 至 500 个会话 ID 和标记内容")
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	m := &e.marks
	if m.rows == nil {
		m.rows = map[string]sessionMark{}
	}
	for _, id := range in.IDs {
		if _, ok := e.app.Service.SessionMetadata(id); !ok {
			return nil, errors.New("会话已过期，请刷新选择")
		}
	}
	for id := range m.rows {
		if _, ok := e.app.Service.SessionMetadata(id); !ok {
			delete(m.rows, id)
			m.revision++
		}
	}
	for _, id := range in.IDs {
		next := m.rows[id]
		if in.Starred != nil {
			next.Starred = *in.Starred
		}
		if in.Color != "" {
			next.Color = in.Color
		}
		if next.Color == "none" {
			next.Color = ""
		}
		if next == (sessionMark{}) {
			delete(m.rows, id)
		} else {
			m.rows[id] = next
		}
	}
	if len(in.IDs) > 0 {
		m.revision++
	}
	return map[string]any{"revision": m.revision, "rows": maps.Clone(m.rows)}, nil
}
