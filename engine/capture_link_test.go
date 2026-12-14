//go:build windows

package engine

import (
	"bufio"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"sync"
	"testing"
	"time"

	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

func TestCapturedFlowLink(t *testing.T) {
	var h history
	entry := Route{ID: 1, Capture: true, Source: "192.0.2.4:24005", Target: "127.0.0.1:443", Process: "dev.first", Chain: []string{"SELECT"}}
	h.add(entry)
	src := source{id: entry.ID, link: &captureLink{history: &h, entry: entry}}
	for _, invalid := range []source{{}, {id: 2, link: src.link}, {id: 1, link: &captureLink{history: &h, entry: Route{ID: 1, Process: "hidden"}}}} {
		if name, done := invalid.FlowLensFlow("other"); name != "" || done != nil {
			t.Fatal("unmatched or excluded source acquired a link")
		}
	}
	if name, done := src.FlowLensFlow(""); name != "" || done != nil {
		t.Fatal("empty flow acquired a link")
	}

	// Two HTTP/2 streams finish out of order. A newer client can already
	// have the same endpoint pair, but must never supply the process name.
	name, first := src.FlowLensFlow("first")
	_, second := src.FlowLensFlow("second")
	reused := entry
	reused.ID, reused.Process = 2, "dev.second"
	h.add(reused)
	real := entry
	real.Flow, real.Chain = "second", []string{"node", "SELECT"}
	h.add(real)
	second()
	var concurrent sync.WaitGroup
	for range 4 {
		concurrent.Go(first)
	}
	concurrent.Wait()
	rows := h.list(10)
	if name != "dev.first" || len(rows) != 4 || rows[0].ID != 1 || rows[0].Flow != "first" ||
		rows[0].Process != name || len(rows[0].Chain) != 0 || rows[1].Flow != "second" || len(rows[1].Chain) != 2 {
		t.Fatalf("unexpected flow links: %+v", rows)
	}
	_, late := src.FlowLensFlow("late")
	h.clear()
	h.add(reused)
	late()
	if rows := h.list(10); len(rows) != 1 || rows[0].ID != reused.ID {
		t.Fatal("delayed callback resurrected a cleared connection")
	}
}

func testCapturedFlowSessions(t *testing.T, e *Engine, api apiFunc) {
	const host, app = "owner.flowlens.test", "dev.flowlens.owner"
	before, settings := *e.capture.Load(), e.https
	defer func() {
		if err := e.applyCapture(before, settings); err != nil {
			t.Error(err)
		}
		e.app.Engine.ClearBypass()
		e.app.Service.ClearSessions()
	}()
	e.app.Service.ClearSessions()
	scope := Capture{Mode: "scope", Apps: []string{app}, Hosts: []string{host}}
	if err := e.applyCapture(scope, HTTPSSettings{Enabled: true, Mode: "allow", Allow: []string{host}}); err != nil {
		t.Fatal(err)
	}
	const rule = `{"name":"local owner test","enabled":true,"logicOperator":"AND","conditions":[{"type":"url_path","operator":"contains","value":"/local-owner"}],"actions":[{"type":"auto_respond","parameters":{"response":{"status":201,"body":"local","contentType":"text/plain"}}}]}`
	var created struct{ Data struct{ ID string } }
	if err := json.Unmarshal([]byte(api("POST", "/api/intercept/rules", rule, 200)), &created); err != nil || created.Data.ID == "" {
		t.Fatal("could not create mock rule")
	}
	defer api("DELETE", "/api/intercept/rules/"+created.Data.ID, "", 200)

	md := &C.Metadata{Type: C.TUN, NetWork: C.TCP, SrcIP: netip.MustParseAddr("192.0.2.4"), SrcPort: 24005,
		DstIP: netip.MustParseAddr("127.0.0.1"), DstPort: 443, SniffHost: host, Process: "dev.excluded"}
	direct := tunnel.Proxies()["DIRECT"]
	if e.inspect(nil, md, direct, nil) {
		t.Fatal("incorrectly captured excluded app")
	}
	md.Process = app
	run := func(request func(net.Conn)) {
		t.Helper()
		client, ingress := net.Pipe()
		defer client.Close()
		client.SetDeadline(time.Now().Add(5 * time.Second))
		done := make(chan bool, 1)
		go func() {
			defer ingress.Close()
			done <- e.inspect(ingress, md, direct, nil)
		}()
		request(client)
		client.Close()
		select {
		case ok := <-done:
			if !ok {
				t.Fatal("missing capture")
			}
		case <-time.After(3 * time.Second):
			t.Fatal("capture did not complete")
		}
	}
	run(func(client net.Conn) {
		c := tls.Client(client, &tls.Config{ServerName: host, RootCAs: x509.NewCertPool()})
		var certErr *tls.CertificateVerificationError
		if err := c.Handshake(); !errors.As(err, &certErr) {
			t.Fatalf("expected client certificate rejection, got %v", err)
		}
	})
	md.DstPort = 80
	run(func(client net.Conn) {
		reader := bufio.NewReader(client)
		for i := range 2 {
			if _, err := fmt.Fprintf(client, "GET /local-owner/%d HTTP/1.1\r\nHost: %s\r\n\r\n", i, host); err != nil {
				t.Fatal(err)
			}
			resp, err := http.ReadResponse(reader, nil)
			if err != nil {
				t.Fatal(err)
			}
			body, err := io.ReadAll(resp.Body)
			resp.Body.Close()
			if err != nil || resp.StatusCode != 201 || string(body) != "local" {
				t.Fatalf("unexpected mock response: %d %q (%v)", resp.StatusCode, body, err)
			}
		}
	})
	sessions, n := e.app.Service.Sessions(1, 10)
	if n != 3 {
		t.Fatalf("wanted 3 local sessions, got %d", n)
	}
	links := map[string]uint64{}
	for _, r := range e.history.list(20) {
		if r.Process == app && r.Flow != "" {
			if len(r.Chain) != 0 || links[r.Flow] != 0 {
				t.Fatalf("invented or duplicate egress: %+v", r)
			}
			links[r.Flow] = r.ID
		}
	}
	for _, row := range sessions {
		if row.ProcessName != app || links[row.ID] == 0 {
			t.Fatalf("missing process or flow link for %s", row.ID)
		}
	}
	if sessions[2].Request.Method != http.MethodConnect || sessions[2].Error == "" ||
		links[sessions[0].ID] != links[sessions[1].ID] || links[sessions[1].ID] == links[sessions[2].ID] {
		t.Fatal("handshake failure and keep-alive requests did not retain their own connection IDs")
	}
}
