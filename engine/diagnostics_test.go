package engine

import (
	"encoding/json"
	"strings"
	"sync"
	"testing"
)

func TestTLSDiagnosticUpdatesAndClear(t *testing.T) {
	e := &Engine{}
	e.initDiagnostics()
	first := source{id: e.history.next.Add(1), diag: &e.diagnostics}
	second := source{id: e.history.next.Add(1), diag: &e.diagnostics}
	first.ProcsTLS("EXAMPLE.TEST:443", "handshake")
	first.ProcsTLS("", "decrypted")
	second.ProcsTLS("[::1]:8443", "no_sni")
	initial := e.diagnosticsList().([]tlsDiagnostic)
	first.ProcsTLS("", "origin_cert")
	first.ProcsTLS("secret", "unknown-code")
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
	first.ProcsTLS("example.test:443", "decrypted")
	if len(e.diagnosticsList().([]tlsDiagnostic)) != 0 || e.annotateTLS([]Route{{ID: first.id}})[0].TLS != "" {
		t.Fatal("late callbacks resurrected cleared records")
	}
	after := source{id: e.history.next.Add(1), diag: &e.diagnostics}
	after.ProcsTLS("host.test:443", "client_rejected")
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
				src.ProcsTLS("test.local:443", "out_of_scope")
				_ = e.annotateTLS([]Route{{ID: src.id}})
			}
		}()
	}
	wg.Wait()
	for _, name := range []string{"secret@example.test:443", "secret.test/api:443", "test.local:secret", "secret\nmalformed:443", "test.local?secret:443"} {
		src := source{id: e.history.next.Add(1), diag: &e.diagnostics}
		src.ProcsTLS(name, "disabled")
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
