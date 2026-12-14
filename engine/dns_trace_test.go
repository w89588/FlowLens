package engine

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/dns"
	D "github.com/miekg/dns"
)

type testDNSServer string

func (s testDNSServer) Address() string  { return string(s) }
func (s testDNSServer) ResetConnection() {}
func (s testDNSServer) ExchangeContext(ctx context.Context, m *D.Msg) (*D.Msg, error) {
	reply := new(D.Msg)
	reply.SetReply(m)
	q := m.Question[0]
	h := D.RR_Header{Name: q.Name, Rrtype: q.Qtype, Class: D.ClassINET, Ttl: 73}
	if strings.HasPrefix(q.Name, "unknown.") {
		reply.Rcode = D.RcodeNameError
		return reply, nil
	}
	if q.Qtype == D.TypeA {
		reply.Answer = []D.RR{&D.A{Hdr: h, A: net.ParseIP("192.0.2.25").To4()}}
	} else {
		reply.Answer = []D.RR{&D.AAAA{Hdr: h, AAAA: net.ParseIP("2001:db8::1")}}
	}
	return reply, nil
}

func TestDiagnosticDNSUpstreamAndCache(t *testing.T) {
	r := dns.NewResolverFromClient(testDNSServer("https://user:password@dns.example:8443/secret-path?token=private#proxy"))
	before := dns.DefaultQueryNotify
	for round := range 2 {
		for _, tc := range []struct {
			q      string
			lookup healthLookup
		}{{"A", r.LookupIPv4}, {"AAAA", r.LookupIPv6}} {
			ips, steps, err := traceDNS(t.Context(), "example.test", tc.lookup)
			if err != nil || len(ips) != 1 || len(steps) != 1 || steps[0].Type != tc.q || steps[0].Outcome != "ok" || steps[0].TTL == nil || *steps[0].TTL > 73 || steps[0].Cached != (round == 1) {
				t.Fatalf("round %d %v %#v %v", round, ips, steps, err)
			}
			if round == 0 && steps[0].Server != "DoH  dns.example:8443" || round == 1 && steps[0].Server != "" {
				t.Fatalf("incorrect attribution %v", steps)
			}
		}
	}
	if before == nil && dns.DefaultQueryNotify != nil {
		t.Fatal("global query observer installed")
	}
	_, steps, err := traceDNS(t.Context(), "unknown.test", r.LookupIPv4)
	if err == nil || len(steps) != 1 || steps[0].Outcome != "nxdomain" {
		t.Fatalf("missing NXDOMAIN %v %v", steps, err)
	}
	w := httptest.NewRecorder()
	e := &Engine{}
	e.queryDNS(w, httptest.NewRequest("POST", "/flowlens/dns-test", strings.NewReader(`{"domain":"other.test"}`)), r.LookupIP)
	var result struct {
		Data struct {
			Trace   []dnsStep
			Answers []string
		}
	}
	view := &result.Data
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &result) != nil || len(view.Trace) != 2 || len(view.Answers) != 2 || strings.ContainsAny(view.Trace[0].Server, "@/#?") || strings.Contains(w.Body.String(), "secret") {
		t.Fatalf("query: %d %s", w.Code, w.Body)
	}
}

func TestDiagnosticDNSIsolation(t *testing.T) {
	r := dns.NewResolverFromClient(testDNSServer("udp://192.0.2.53:53"))
	ips, steps, err := traceDNS(t.Context(), "explicit.test", func(ctx context.Context, domain string) ([]netip.Addr, error) {
		_, _ = r.LookupIPv4(ctx, "bootstrap.test")
		_, _ = r.LookupIPv4(t.Context(), "unrelated.test")
		return r.LookupIPv4(ctx, domain)
	})
	if err != nil || len(ips) != 1 || len(steps) != 1 || steps[0].Cached {
		t.Fatalf("unrelated lookups included %v %v", steps, err)
	}
	w := httptest.NewRecorder()
	e := &Engine{}
	e.queryDNS(w, httptest.NewRequest("POST", "/flowlens/dns-test", strings.NewReader(`{"domain":"example.test"}`)), func(context.Context, string) ([]netip.Addr, error) {
		return nil, errors.New("upstream secret auth token")
	})
	if strings.Contains(w.Body.String(), "secret") || !strings.Contains(w.Body.String(), "issue") {
		t.Fatal("unsafe failure message")
	}
	d := dnsObservation{domain: "x.test"}
	d.observe(dns.QueryRecord{Question: D.Question{Name: "x.test.", Qtype: D.TypeA}, Start: time.Now(), Err: errors.New("secret")})
	if d.a == nil || d.a.Outcome != "failed" {
		t.Fatal("missing failure")
	}
	d.done = true
	d.observe(dns.QueryRecord{Question: D.Question{Name: "x.test.", Qtype: D.TypeAAAA}})
	if d.aaaa != nil {
		t.Fatal("late reply was not ignored")
	}
}

func TestDiagnosticDNSEndpointLabels(t *testing.T) {
	for raw, want := range map[string]string{
		"tls://[2001:db8::1]:853":                        "DoT  [2001:db8::1]:853",
		"dns.example:853":                                "DoQ  dns.example:853",
		"https://a:b@dns.example/query?key=secret#group": "DoH  dns.example",
		"https://[fe80::1%25hidden]:443/path":            "",
		"system(udp://192.0.2.1:53,udp://192.0.2.2:53)":  "系统解析器",
		"opaque://user@dns.test:2222/token":              "",
		"invalid":                                        "", "https://server:65536/": "", "udp://x.test:0": "",
	} {
		if got := dnsServerLabel(raw); got != want {
			t.Errorf("got %q, want %q", got, want)
		}
	}
}
