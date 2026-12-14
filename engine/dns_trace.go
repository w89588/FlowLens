package engine

import (
	"context"
	"net"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/dns"
	D "github.com/miekg/dns"
)

// Scope diagnostics to the clicked query. A late AAAA reply, bootstrap DNS
// request or background retry must never appear in the next result.
type dnsStep struct {
	Type    string  `json:"type"`
	Cached  bool    `json:"cached"`
	Server  string  `json:"server,omitempty"`
	Millis  float64 `json:"ms"`
	TTL     *uint32 `json:"ttl,omitempty"`
	Outcome string  `json:"outcome"`
}
type dnsObservation struct {
	domain  string
	mu      sync.Mutex
	done    bool
	a, aaaa *dnsStep
}

func dnsServerLabel(raw string) string {
	// Omit credentials, path, query, ECS, interface, fragments and proxy names.
	if len(raw) > 4096 || raw == "" {
		return ""
	}
	if strings.HasPrefix(raw, "system(") || strings.HasPrefix(raw, "system[") {
		return "系统解析器"
	}
	if strings.HasPrefix(raw, "rcode://") {
		return "本地响应规则"
	}
	if !strings.Contains(raw, "://") {
		if _, _, err := net.SplitHostPort(raw); err != nil {
			return ""
		}
		raw = "quic://" + raw
	}
	u, err := url.Parse(raw)
	if err != nil || u == nil || u.Opaque != "" || !basicHost(u.Hostname()) {
		return ""
	}
	protocol := map[string]string{"udp": "UDP", "tcp": "TCP", "tls": "DoT", "https": "DoH", "quic": "DoQ", "http": "HTTP"}[u.Scheme]
	if protocol == "" {
		return ""
	}
	name := u.Hostname()
	if port := u.Port(); port != "" {
		if n, err := strconv.ParseUint(port, 10, 16); err != nil || n == 0 {
			return ""
		}
		name = net.JoinHostPort(name, port)
	}
	return protocol + "  " + name
}

func (d *dnsObservation) observe(r dns.QueryRecord) {
	q := r.Question
	if !strings.EqualFold(strings.TrimSuffix(q.Name, "."), d.domain) || (q.Qtype != D.TypeA && q.Qtype != D.TypeAAAA) {
		return
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	slot := &d.a
	if q.Qtype == D.TypeAAAA {
		slot = &d.aaaa
	}
	if d.done || *slot != nil {
		return
	}
	s := &dnsStep{Type: D.TypeToString[q.Qtype], Cached: r.Cached, Outcome: "failed"}
	if !r.Cached {
		if !r.Start.IsZero() {
			s.Millis = max(0, ms(time.Since(r.Start)))
		}
		s.Server = dnsServerLabel(r.Upstream)
	}
	if r.Err == nil && r.Msg != nil {
		s.Outcome = "empty"
		switch r.Msg.Rcode {
		case D.RcodeNameError:
			s.Outcome = "nxdomain"
		case D.RcodeSuccess:
			for _, rr := range r.Msg.Answer {
				if rr == nil || rr.Header().Rrtype != q.Qtype {
					continue
				}
				ttl := rr.Header().Ttl
				if s.TTL == nil || ttl < *s.TTL {
					s.TTL = &ttl
				}
				s.Outcome = "ok"
			}
		default:
			s.Outcome = "failed"
		}
	}
	*slot = s
}

func traceDNS(ctx context.Context, domain string, lookup healthLookup) ([]netip.Addr, []dnsStep, error) {
	d := dnsObservation{domain: domain}
	ips, err := lookup(dns.WithFlowLensQueryNotify(ctx, d.observe), domain)
	d.mu.Lock()
	defer d.mu.Unlock()
	d.done = true
	var steps []dnsStep
	for _, s := range []*dnsStep{d.a, d.aaaa} {
		if s != nil {
			steps = append(steps, *s)
		}
	}
	return ips, steps, err
}

// Snapshot resolver pointers before network I/O. Do not hold the engine lock
// during the lookup or request DNS servers selected by the UI.
func (e *Engine) activeDNS(domain string) (healthLookup, string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if node, ok := resolver.DefaultHosts.Search(domain, false); ok {
		addresses := append([]netip.Addr(nil), node.IPs...)
		return func(context.Context, string) ([]netip.Addr, error) { return addresses, nil }, "hosts"
	}
	r := resolver.DefaultResolver
	source := "mihomo"
	if r == nil || !r.Invalid() {
		r = resolver.SystemResolver
		source = "system"
	}
	if resolver.DisableIPv6 {
		return r.LookupIPv4, source
	}
	return r.LookupIP, source
}
