package engine

import (
	"errors"
	"net/http"
	"strconv"
)

// The active reader requests deltas for one session explicitly. Never put
// message bodies on the shared change feed. Offsets count all messages,
// including those that fell outside the service's count and byte budgets.
type captureTimelinePage struct {
	Row      any `json:"row"`
	Offset   int `json:"offset"`
	Retained int `json:"retained"`
}

func timelineWindow(after, count, retained int) (captureTimelinePage, int, error) {
	if after < 0 || count < retained || retained < 0 || after > count {
		return captureTimelinePage{}, 0, errors.New("流消息游标已过期，请重新打开会话")
	}
	first := count - retained
	offset := max(first, after)
	return captureTimelinePage{Offset: offset, Retained: retained}, offset - first, nil
}

func (e *Engine) captureTimeline(r *http.Request) (any, error) {
	q := r.URL.Query()
	id := q.Get("id")
	after, err := strconv.Atoi(q.Get("after"))
	if r.Method != http.MethodGet || id == "" || len(id) > 256 || err != nil || after < 0 {
		return nil, errors.New("无效的流消息查询")
	}
	switch q.Get("kind") {
	case "ws":
		row, ok := e.app.Service.WSSession(id)
		if !ok {
			return nil, errors.New("WebSocket 会话已过期")
		}
		page, start, err := timelineWindow(after, row.MessageCount, len(row.Messages))
		if err != nil {
			return nil, err
		}
		row.Messages = row.Messages[start:]
		page.Row = row
		return page, nil
	case "stream":
		row, ok := e.app.Service.StreamSession(id)
		if !ok {
			return nil, errors.New("流式会话已过期")
		}
		page, start, err := timelineWindow(after, row.MessageCount, len(row.Messages))
		if err != nil {
			return nil, err
		}
		row.Messages = row.Messages[start:]
		page.Row = row
		return page, nil
	default:
		return nil, errors.New("不支持的流消息类型")
	}
}
