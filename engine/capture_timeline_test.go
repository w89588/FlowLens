package engine

import (
	"encoding/json"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/mintfog/sniffy/internal/app"
	"github.com/mintfog/sniffy/internal/core"
	"github.com/mintfog/sniffy/internal/flow"
	"github.com/mintfog/sniffy/internal/service"
)

func TestCaptureTimeline(t *testing.T) {
	s := service.New(nil, core.NewEventBus(), "", "")
	s.StartRecording()
	e := &Engine{app: &app.App{Service: s}}
	s.RecordWSSession(&flow.WSSession{
		ID: "ws", Status: "open", MessageCount: 501,
		Messages: []flow.WSMessage{{Type: flow.WSText, Data: []byte("previous")}, {Type: flow.WSText, Data: []byte("latest")}},
	}, nil)
	s.RecordStreamSession(&flow.StreamSession{
		ID: "stream", Status: "open", Kind: flow.StreamSSE, MessageCount: 501,
		Messages: []flow.StreamMessage{{Data: []byte("previous")}, {Data: []byte("latest")}},
	}, nil)
	for _, kind := range []string{"stream", "ws"} {
		for _, after := range []string{"500", "499", "1", "501"} {
			url := "/flowlens/timeline?id=" + kind + "&kind=" + kind + "&after=" + after
			result, err := e.captureTimeline(httptest.NewRequest("GET", url, nil))
			if err != nil {
				t.Fatal(err)
			}
			b, err := json.Marshal(result)
			if err != nil {
				t.Fatal(err)
			}
			text := string(b)
			if !strings.Contains(text, "\"retained\":2") ||
				strings.Contains(text, "previous") != (after == "499" || after == "1") ||
				strings.Contains(text, "latest") != (after != "501") ||
				(after == "1" && !strings.Contains(text, "\"offset\":499")) {
				t.Fatalf("%s: %s", url, text)
			}
		}
	}
	for _, q := range []string{"id=ws&kind=ws&after=502", "id=ws&kind=ws&after=-1", "id=ws&kind=stream&after=2", "id=ws&kind=wrong&after=0", "id=&kind=ws&after=0", "id=ws&kind=ws"} {
		if _, err := e.captureTimeline(httptest.NewRequest("GET", "/flowlens/timeline?"+q, nil)); err == nil {
			t.Fatalf("accepted %q", q)
		}
	}
}
