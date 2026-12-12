//go:build windows

package engine

import (
	"context"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/mintfog/sniffy/internal/service"
)

// Run with -benchtime=1x. The setup cost (including encryption) is excluded.
// Simulate a restart before every lookup so summaries cannot be primed by writes.
func BenchmarkArchiveDisk(b *testing.B) {
	const n = 1200
	source := &Engine{home: b.TempDir()}
	if _, err := source.workspaceCommand(workspaceRequest{Action: "enable", Enabled: true, Policy: &archivePolicy{Mode: "all"}}); err != nil {
		b.Fatal(err)
	}
	at := time.Now().UnixMilli() - n
	for i := range n {
		id := fmt.Sprint(i)
		row := service.HTTPSessionDTO{ID: id, Request: service.HTTPRequestDTO{Method: "GET", URL: "https://fixture.invalid/items/" + id, Body: strings.Repeat("x", 8192)}}
		if err := source.saveArchivedSession(archiveKey(at+int64(i), id), row); err != nil {
			b.Fatal(err)
		}
	}
	for _, step := range []string{"restart", "first-page", "keyword-page", "keyword-miss", "clean"} {
		b.Run(step, func(b *testing.B) {
			b.ReportAllocs()
			for i := 0; i < b.N; i++ {
				b.StopTimer()
				e := &Engine{home: source.home}
				ctx, cancel := context.WithCancel(b.Context())
				if step == "restart" {
					b.StartTimer()
				}
				e.startCaptureWorkspace(ctx)
				if step != "restart" {
					q := workspaceRequest{Action: "list", Progressive: true}
					switch step {
					case "keyword-page":
						q.Search = "items"
					case "keyword-miss":
						q.Search = "never.test"
					case "clean":
						q.Action = "clean"
						q.Until = at + n
					}
					b.StartTimer()
					then := time.Now()
					out, err := e.captureArchive(q)
					b.ReportMetric(float64(time.Since(then).Nanoseconds()), "first-ns")
					if err != nil {
						b.Fatal(err)
					}
					if step == "clean" || step == "keyword-miss" {
						for out.(map[string]any)["more"] == true {
							if v, ok := out.(map[string]any)["cursor"].(string); ok {
								q.Cursor = v
							}
							q.Anchor = out.(map[string]any)["anchor"].(string)
							out, err = e.captureArchive(q)
							if err != nil {
								b.Fatal(err)
							}
						}
					}
					if step != "clean" && step != "keyword-miss" && len(out.(map[string]any)["rows"].([]any)) != 30 {
						b.Fatal("bad page")
					}
				}
				b.StopTimer()
				cancel()
				e.stopCaptureWorkspace()
			}
		})
	}
}
