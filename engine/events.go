package engine

import (
	"context"
	"encoding/json"
	"net/http"
	"sync"
	"time"

	"github.com/mintfog/sniffy/internal/core"
	"github.com/mintfog/sniffy/internal/service"
)

// Never put backpressure on a proxied connection. The UI reconciles on a
// subscriber overflow, on reconnect and at a much slower periodic interval.
type changeHub struct {
	mu      sync.Mutex
	clients map[chan any]struct{}
}
type change struct {
	Kind  string `json:"kind"`
	Row   any    `json:"row,omitempty"`
	Floor uint64 `json:"floor,omitempty"`
}

func (h *changeHub) subscribe() (chan any, func()) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.clients == nil {
		h.clients = make(map[chan any]struct{})
	}
	c := make(chan any, 128)
	h.clients[c] = struct{}{}
	return c, func() { h.mu.Lock(); delete(h.clients, c); h.mu.Unlock() }
}
func (h *changeHub) publish(v change) {
	h.mu.Lock()
	defer h.mu.Unlock()
	for c := range h.clients {
		select {
		case c <- v:
		default:
			for len(c) > 1 {
				select {
				case <-c:
				default:
				}
			}
			c <- change{Kind: "reset"}
		}
	}
}
func (e *Engine) watchSessions(ctx context.Context) {
	e.history.notify = e.changes.publish
	events, unsubscribe := e.app.Service.Bus().Subscribe()
	go func() {
		defer unsubscribe()
		for {
			select {
			case <-ctx.Done():
				return
			case event, ok := <-events:
				if !ok {
					return
				}
				switch v := event.Payload.(type) {
				case service.HTTPSessionEvent:
					if event.Type == core.EventFlowCompleted {
						if v.Error != "" {
							e.timings.failed(v.ID)
						}
						e.archiveFlow(v.ID)
					}
					// Only emit row fields. Larger bodies and headers are read on demand.
					v.Request.Body = ""
					v.Request.Headers = nil
					v.Request.HeadersB64 = nil
					v.IconData = ""
					v.Executions = nil
					if v.Response != nil {
						resp := *v.Response
						resp.Body = ""
						resp.Headers = nil
						resp.HeadersB64 = nil
						v.Response = &resp
					}
					e.changes.publish(change{"http", v.HTTPSessionDTO, v.Floor})
				case service.WSDeltaDTO:
					e.changes.publish(change{"ws", v.Session, v.Floor})
				case service.StreamDeltaDTO:
					e.changes.publish(change{"stream", v.Session, v.Floor})
				default:
					switch event.Type {
					case core.EventSessionFloors:
						e.changes.publish(change{Kind: "reset"})
					case core.EventBreakpointHit, core.EventBreakpointResolved:
						e.changes.publish(change{Kind: "pause"})
					}
				}
			}
		}
	}()
}

func (e *Engine) streamChanges(w http.ResponseWriter, r *http.Request, remote bool) {
	f, ok := w.(http.Flusher)
	if !ok {
		http.Error(w, "stream unavailable", 503)
		return
	}
	c, done := e.changes.subscribe()
	defer done()
	w.Header().Set("Content-Type", "application/x-ndjson")
	w.Header().Set("Cache-Control", "no-store")
	out := json.NewEncoder(w)
	emit := func(v any) bool {
		_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(20 * time.Second))
		if out.Encode(v) != nil {
			return false
		}
		f.Flush()
		return true
	}
	if !emit(change{Kind: "ready"}) {
		return
	}
	heartbeat := time.NewTicker(10 * time.Second)
	defer heartbeat.Stop()
	for {
		select {
		case <-r.Context().Done():
			return
		case <-e.lifecycle.Done():
			return
		case <-heartbeat.C:
			if !emit(change{Kind: "heartbeat"}) {
				return
			}
		case event := <-c:
			if v, ok := event.(change); ok {
				if remote && v.Kind == "tls" {
					continue
				}
				if !remote && v.Kind == "route" {
					if row, ok := v.Row.(Route); ok {
						v.Row = e.annotateTLS([]Route{row})[0]
						event = v
					}
				}
			}
			if !emit(event) {
				return
			}
		}
	}
}
