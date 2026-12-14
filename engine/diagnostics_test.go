package engine

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestTLSDiagnosticUpdatesAndClear(t *testing.T) {
	e := &Engine{}
	e.initDiagnostics()
	first := source{id: e.history.next.Add(1), diag: &e.diagnostics}
	second := source{id: e.history.next.Add(1), diag: &e.diagnostics}
	first.FlowLensTLS("EXAMPLE.TEST:443", "handshake")
	first.FlowLensTLS("", "decrypted")
	second.FlowLensTLS("[::1]:8443", "no_sni")
	initial := e.diagnosticsList().([]tlsDiagnostic)
	first.FlowLensTLS("", "origin_cert")
	first.FlowLensTLS("secret", "unknown-code")
	current := e.diagnosticsList().([]tlsDiagnostic)
	if len(initial) != 2 || initial[0].Host != "[::1]:8443" || initial[1].Code != "decrypted" {
		t.Fatalf("unexpected snapshot: %+v", initial)
	}
	if len(current) != 2 || current[0].Code != "origin_cert" || current[0].Host != "example.test:443" || current[0].At <= 0 {
		t.Fatalf("unexpected outcome: %+v", current)
	}
	// Initial and dial records share the same route ID.
	routes := e.annotateTLS([]Route{{ID: first.id}, {ID: first.id}, {ID: second.id}, {ID: 100}})
	if routes[0].TLS != current[0].Reason || routes[1].TLS != routes[0].TLS || routes[2].TLS != current[1].Reason || routes[3].TLS != "" {
		t.Fatalf("unexpected annotations: %+v", routes)
	}
	e.clearDiagnostics()
	first.FlowLensTLS("example.test:443", "decrypted")
	if len(e.diagnosticsList().([]tlsDiagnostic)) != 0 || e.annotateTLS([]Route{{ID: first.id}})[0].TLS != "" {
		t.Fatal("late callbacks resurrected cleared records")
	}
	after := source{id: e.history.next.Add(1), diag: &e.diagnostics}
	after.FlowLensTLS("host.test:443", "client_rejected")
	if len(e.diagnosticsList().([]tlsDiagnostic)) != 1 {
		t.Fatal("new connections were discarded after clear")
	}
}

func TestTLSDiagnosticBoundedAndRedacted(t *testing.T) {
	e := &Engine{}
	e.initDiagnostics()
	var wg sync.WaitGroup
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for j := 0; j < tlsDiagnosticLimit/2; j++ {
				src := source{id: e.history.next.Add(1), diag: &e.diagnostics}
				src.FlowLensTLS("test.local:443", "out_of_scope")
				_ = e.annotateTLS([]Route{{ID: src.id}})
			}
		}()
	}
	wg.Wait()
	for _, name := range []string{"secret@example.test:443", "secret.test/api:443", "test.local:secret", "secret\nmalformed:443", "test.local?secret:443"} {
		src := source{id: e.history.next.Add(1), diag: &e.diagnostics}
		src.FlowLensTLS(name, "disabled")
	}
	rows := e.diagnosticsList().([]tlsDiagnostic)
	if len(rows) != tlsDiagnosticLimit || len(e.diagnostics.byRoute) != tlsDiagnosticLimit {
		t.Fatalf("unexpected size: %d entries / %d index", len(rows), len(e.diagnostics.byRoute))
	}
	b, err := json.Marshal(rows)
	if err != nil || strings.Contains(string(b), "secret") || strings.Contains(string(b), "route") {
		t.Fatal("diagnostic response exposed private data or failed to serialize")
	}
}

func TestPairedTLSOutcomes(t *testing.T) {
	e := &Engine{lifecycle: context.Background()}
	e.initDiagnostics()
	e.history.notify = e.changes.publish
	src := source{id: e.history.next.Add(1), diag: &e.diagnostics}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		e.dispatch(w, r, true)
	}))
	defer server.Close()
	client := server.Client()
	client.Timeout = 5 * time.Second
	resp, err := client.Get(server.URL + "/flowlens/changes")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	stream := json.NewDecoder(resp.Body)
	next := func(kind string) map[string]any {
		t.Helper()
		var ev struct {
			Kind string
			Row  map[string]any
		}
		if err := stream.Decode(&ev); err != nil || ev.Kind != kind {
			t.Fatalf("want %s, got %+v (%v)", kind, ev, err)
		}
		return ev.Row
	}
	next("ready")
	src.FlowLensTLS("private-only.test:443", "unknown raw error")
	src.FlowLensTLS("private-only.test:443", "client_rejected")
	update := next("tls")
	if len(update) != 2 || update["id"] != float64(src.id) || update["tls"] != tlsReasons["client_rejected"] {
		t.Fatalf("unexpected remote TLS fields: %+v", update)
	}
	e.history.add(Route{ID: src.id, Flow: "test", Capture: true})
	if row := next("route"); row["tls"] != update["tls"] || row["host"] != nil {
		t.Fatalf("unexpected route update: %+v", row)
	}
	src.FlowLensTLS("", "origin_cert")
	rec := httptest.NewRecorder()
	e.dispatch(rec, httptest.NewRequest("GET", "/flowlens/history", nil), true)
	var result struct{ Data []Route }
	if err := json.Unmarshal(rec.Body.Bytes(), &result); err != nil || len(result.Data) != 1 ||
		result.Data[0].TLS != tlsReasons["origin_cert"] || strings.Contains(rec.Body.String(), "private-only") {
		t.Fatalf("unexpected paired snapshot: %s (%v)", rec.Body, err)
	}
}
