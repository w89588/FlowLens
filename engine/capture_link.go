package engine

import "time"

// Only inspect creates this immutable snapshot, after checking capture scope.
// Never infer a caller from a target, a reused source port, or an HTTP header.
type captureLink struct {
	history *history
	entry   Route
}

// FlowLensFlow runs on Sniffy's original RemoteAddr before the first session
// snapshot. Each HTTP/2 stream or keep-alive request gets its own callback.
func (s source) FlowLensFlow(id string) (string, func()) {
	link := s.link
	if id == "" || s.id == 0 || link == nil || link.history == nil || !link.entry.Capture || link.entry.ID != s.id {
		return "", nil
	}
	row := link.entry
	row.Flow, row.At = id, time.Now().UnixMilli()
	// inspect knows the selected group, but no actual egress is known for a
	// rejected handshake, a mock response or a pooled upstream connection.
	row.Chain = nil
	return row.Process, func() { link.history.linkUndialed(row) }
}

func (h *history) linkUndialed(row Route) {
	h.mu.Lock()
	defer h.mu.Unlock()
	seen := false
	for i := len(h.entries) - 1; i >= 0; i-- {
		r := &h.entries[i]
		if r.Flow == row.Flow {
			return // preserve a real dial (including a failed one) or prior callback
		}
		if r.ID == row.ID && r.Capture {
			seen = true
		}
	}
	if seen { // never resurrect a cleared or evicted connection
		h.addLocked(row)
	}
}
