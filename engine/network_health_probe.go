package engine

import (
	"bufio"
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"io"
	"net"
	"net/http"
	"net/netip"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mihomo/component/resolver"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
	"golang.org/x/net/idna"
)

type healthRequest struct {
	Action   string   `json:"action"`
	Domain   string   `json:"domain"`
	Resolver string   `json:"resolver"`
	Nodes    []string `json:"nodes"`
	Exit     bool     `json:"exit"`
	Confirm  bool     `json:"confirm"`
}

type healthLookup func(context.Context, string) ([]netip.Addr, error)
type healthAnswer struct {
	Trace     []dnsStep    `json:"trace,omitempty"`
	Resolver  string       `json:"resolver"`
	Millis    int64        `json:"ms"`
	Addresses []netip.Addr `json:"addresses,omitempty"`
	Issue     string       `json:"issue,omitempty"`
}
type healthProbe struct {
	Node      string `json:"node"`
	Connect   *int64 `json:"connect,omitempty"`
	TLS       *int64 `json:"tls,omitempty"`
	First     *int64 `json:"first,omitempty"`
	Total     int64  `json:"total"`
	Code      int    `json:"code,omitempty"`
	Issue     string `json:"issue,omitempty"`
	IP        string `json:"ip,omitempty"`
	Region    string `json:"region,omitempty"`
	ExitIssue string `json:"exitIssue,omitempty"`
}
type healthResult struct {
	Domain  string         `json:"domain"`
	DNS     []healthAnswer `json:"dns"`
	Results []healthProbe  `json:"results"`
}

const exitDomain = "www.cloudflare.com"
const connectivityDomain = "www.gstatic.com"

var blockedHealthNetworks = []netip.Prefix{
	netip.MustParsePrefix("0.0.0.0/8"), netip.MustParsePrefix("100.64.0.0/10"),
	netip.MustParsePrefix("168.63.129.16/32"), // Azure host services
	netip.MustParsePrefix("192.0.0.0/24"), netip.MustParsePrefix("192.0.2.0/24"),
	netip.MustParsePrefix("192.88.99.0/24"), netip.MustParsePrefix("198.18.0.0/15"),
	netip.MustParsePrefix("198.51.100.0/24"), netip.MustParsePrefix("203.0.113.0/24"),
	netip.MustParsePrefix("240.0.0.0/4"), netip.MustParsePrefix("2001::/23"),
	netip.MustParsePrefix("2001:db8::/32"), netip.MustParsePrefix("2002::/16"),
	netip.MustParsePrefix("3fff::/20"),
}

func healthPublic(addr netip.Addr) bool {
	if !addr.IsGlobalUnicast() || addr.IsPrivate() || addr.Is4In6() || addr.Zone() != "" {
		return false
	}
	if addr.Is6() && addr.As16()[0]&0xe0 != 0x20 {
		return false
	}
	for _, p := range blockedHealthNetworks {
		if p.Contains(addr) {
			return false
		}
	}
	return true
}

func healthDomain(value string) (string, error) {
	errInvalid := errors.New("仅支持公开网站域名，不含协议、路径、账号或端口")
	if len(value) > 1024 {
		return "", errInvalid
	}
	host, err := idna.Lookup.ToASCII(strings.ToLower(strings.TrimSuffix(strings.TrimSpace(value), ".")))
	if err != nil || !basicHost(host) || !strings.Contains(host, ".") {
		return "", errInvalid
	}
	if _, err := netip.ParseAddr(host); err == nil {
		return "", errInvalid
	}
	for _, suffix := range []string{"local", "localhost", "arpa", "internal", "localdomain", "lan", "home", "corp", "onion", "invalid", "test", "example", "alt"} {
		if strings.HasSuffix(host, "."+suffix) {
			return "", errInvalid
		}
	}
	tld := host[strings.LastIndexByte(host, '.')+1:]
	if len(tld) < 2 {
		return "", errInvalid
	}
	for _, c := range tld {
		if c < 'a' || c > 'z' {
			if !strings.HasPrefix(tld, "xn--") {
				return "", errInvalid
			}
		}
	}
	return host, nil
}

// The UI can only select an existing in-process resolver role. No DNS server,
// port, proxy endpoint, HTTP path, headers or credentials come from the request.
// Mihomo's Invalid method is named counterintuitively. It reports true
// when a resolver has a configured upstream, matching LookupIPWithResolver.
func healthResolvers() []string {
	roles := []string{"default"}
	if r := resolver.DirectHostResolver; r != nil && r.Invalid() {
		roles = append(roles, "direct")
	}
	if r := resolver.ProxyServerHostResolver; r != nil && r.Invalid() {
		roles = append(roles, "proxy")
	}
	return roles
}
func selectedLookup(role string) healthLookup {
	var r resolver.Resolver
	switch role {
	case "default":
		return resolver.LookupIP
	case "direct":
		r = resolver.DirectHostResolver
	case "proxy":
		r = resolver.ProxyServerHostResolver
	default:
		return nil
	}
	if r == nil || !r.Invalid() {
		return nil
	}
	return r.LookupIP
}

func healthResolve(ctx context.Context, role, host string, lookup healthLookup) healthAnswer {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	start := time.Now()
	ips, steps, err := traceDNS(ctx, host, lookup)
	a := healthAnswer{Resolver: role, Millis: time.Since(start).Milliseconds(), Trace: steps}
	if err != nil || len(ips) == 0 || len(ips) > 128 {
		a.Issue = "解析失败或记录异常"
		return a
	}
	// Reject the entire result on a mixed public/private answer. Connect by
	// numeric address only. TLS and HTTP still verify the requested hostname.
	for _, ip := range ips {
		if !healthPublic(ip.Unmap()) {
			a.Issue = "包含内网、虚拟或保留地址，已阻止连接"
			return a
		}
	}
	for _, ip := range ips {
		ip = ip.Unmap()
		if !slices.Contains(a.Addresses, ip) {
			a.Addresses = append(a.Addresses, ip)
		}
		if len(a.Addresses) == 12 {
			break
		}
	}
	return a
}

// Reject addresses assigned directly to this machine as well as configured
// fake-IP pools outside the common 198.18.0.0/15 range.
func (e *Engine) checkProbeDestination(a *healthAnswer) {
	if a.Issue != "" {
		return
	}
	local, _ := localIPs(false)
	e.mu.Lock()
	defer e.mu.Unlock()
	for _, ip := range a.Addresses {
		blocked := resolver.IsFakeIP(ip) || resolver.IsFakeBroadcastIP(ip)
		blocked = blocked || slices.Contains(local, ip.Unmap())
		if blocked {
			a.Addresses = nil
			a.Issue = "解析指向本机或虚拟地址，已阻止连接"
			return
		}
	}
}

func (h *networkHealth) beginProbe(now time.Time) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.probing || now.Before(h.next) {
		return false
	}
	h.probing = true
	h.next = now.Add(12 * time.Second)
	return true
}
func (h *networkHealth) endProbe() { h.mu.Lock(); h.probing = false; h.mu.Unlock() }

func (e *Engine) runHealth(ctx context.Context, q healthRequest) (healthResult, error) {
	var v healthResult
	invalid := errors.New("请选择已配置的解析器及最多三个不同节点")
	if !q.Confirm {
		return v, invalid
	}
	switch q.Action {
	case "connect":
		if q.Domain != "" || q.Exit {
			return v, invalid
		}
		q.Domain = connectivityDomain
	case "dns":
		if len(q.Nodes) > 0 || q.Exit {
			return v, invalid
		}
	case "site":
	default:
		return v, invalid
	}
	domain, err := healthDomain(q.Domain)
	if err != nil {
		return v, err
	}
	if q.Action != "dns" && (len(q.Nodes) == 0 || len(q.Nodes) > 3) {
		return v, invalid
	}
	e.mu.Lock()
	lookup := selectedLookup(q.Resolver)
	proxies := tunnel.AllProxies()
	generation := e.health.generation()
	e.mu.Unlock()
	if lookup == nil {
		return v, invalid
	}
	for i, n := range q.Nodes {
		if len(n) > 512 || n == "" || !healthEligible(proxies[n]) || slices.Contains(q.Nodes[:i], n) {
			return v, invalid
		}
	}
	h := &e.health
	if !h.beginProbe(time.Now()) {
		return v, errors.New("正在检测或请求过于频繁，请间隔 12 秒再试")
	}
	defer h.endProbe()
	result := func() (healthResult, error) {
		if h.generation() != generation {
			return healthResult{}, errors.New("检测期间配置已变更，请重新检测")
		}
		return v, nil
	}
	ctx, cancel := context.WithTimeout(ctx, 24*time.Second)
	defer cancel()
	if e.lifecycle != nil {
		stop := context.AfterFunc(e.lifecycle, cancel)
		defer stop()
	}
	v.Domain = domain
	a := healthResolve(ctx, q.Resolver, domain, lookup)
	e.checkProbeDestination(&a)
	v.DNS = []healthAnswer{a}
	if q.Action == "dns" {
		sys := healthResolve(ctx, "system", domain, func(ctx context.Context, host string) ([]netip.Addr, error) {
			return net.DefaultResolver.LookupNetIP(ctx, "ip", host+".")
		})
		e.checkProbeDestination(&sys)
		v.DNS = append(v.DNS, sys)
		return result()
	}
	if a.Issue != "" || h.generation() != generation {
		return result()
	}
	var exit healthAnswer
	if q.Exit {
		if domain == exitDomain {
			exit = a
		} else {
			exit = healthResolve(ctx, q.Resolver, exitDomain, lookup)
			e.checkProbeDestination(&exit)
		}
	}
	v.Results = make([]healthProbe, len(q.Nodes))
	var wg sync.WaitGroup
	for i, n := range q.Nodes {
		wg.Add(1)
		go func() {
			defer wg.Done()
			proxy := proxies[n]
			dial := func(ctx context.Context, ip netip.Addr) (net.Conn, error) {
				return proxy.DialContext(ctx, &C.Metadata{NetWork: C.TCP, Type: C.INNER, DstIP: ip, DstPort: 443, Process: "FlowLens"})
			}
			row := probeHTTPS(ctx, dial, domain, a.Addresses[0], q.Action, nil)
			row.Node = n
			if q.Action == "connect" && ctx.Err() == nil {
				delay := C.DelayHistory{Time: time.Now()}
				if row.Code > 0 {
					delay.Delay = uint16(max(1, row.Total))
				}
				h.recordDelay(generation, n, delay)
			}
			if q.Exit {
				if exit.Issue != "" {
					row.ExitIssue = exit.Issue
				} else {
					out := probeHTTPS(ctx, dial, exitDomain, exit.Addresses[0], "exit", nil)
					row.IP, row.Region, row.ExitIssue = out.IP, out.Region, out.Issue
				}
			}
			v.Results[i] = row
		}()
	}
	wg.Wait()
	return result()
}

type probeDial func(context.Context, netip.Addr) (net.Conn, error)

func readTrace(r io.Reader) (string, string) {
	b, err := io.ReadAll(io.LimitReader(r, 4097))
	if err != nil || len(b) > 4096 {
		return "", ""
	}
	var ip, region string
	for _, line := range strings.Split(string(b), "\n") {
		k, v, _ := strings.Cut(strings.TrimSpace(line), "=")
		switch k {
		case "ip":
			a, err := netip.ParseAddr(v)
			if err == nil && healthPublic(a) {
				ip = a.String()
			}
		case "loc":
			if len(v) == 2 && v[0] >= 'A' && v[0] <= 'Z' && v[1] >= 'A' && v[1] <= 'Z' {
				region = v
			}
		}
	}
	return ip, region
}

func probeHTTPS(ctx context.Context, dial probeDial, domain string, ip netip.Addr, action string, roots *x509.CertPool) (v healthProbe) {
	start := time.Now()
	defer func() { v.Total = time.Since(start).Milliseconds() }()
	if !healthPublic(ip) {
		v.Issue = "非公网地址，已拒绝"
		return
	}
	ctx, cancel := context.WithTimeout(ctx, 7*time.Second)
	defer cancel()
	elapsed := func(start time.Time) *int64 { ms := time.Since(start).Milliseconds(); return &ms }
	conn, err := dial(ctx, ip)
	if err != nil || conn == nil {
		v.Issue = "节点或 TCP 连接失败"
		return
	}
	v.Connect = elapsed(start)
	defer conn.Close()
	stop := context.AfterFunc(ctx, func() { conn.Close() })
	defer stop()
	deadline, _ := ctx.Deadline()
	if conn.SetDeadline(deadline) != nil {
		v.Issue = "连接无法设置超时"
		return
	}
	secure := tls.Client(conn, &tls.Config{ServerName: domain, MinVersion: tls.VersionTLS12, RootCAs: roots})
	phase := time.Now()
	if secure.HandshakeContext(ctx) != nil {
		v.Issue = "TLS 握手或证书校验失败"
		return
	}
	v.TLS = elapsed(phase)
	method, path := http.MethodHead, "/"
	if action == "exit" && domain == exitDomain {
		method, path = http.MethodGet, "/cdn-cgi/trace"
	}
	if action == "connect" && domain == connectivityDomain {
		path = "/generate_204"
	}
	req, err := http.NewRequestWithContext(ctx, method, "https://"+domain+path, nil)
	if err != nil {
		v.Issue = "域名格式错误"
		return
	}
	req.Close = true
	req.Header.Set("User-Agent", "FlowLens")
	phase = time.Now()
	if req.Write(secure) != nil {
		v.Issue = "请求发送失败"
		return
	}
	// A single HTTP request, no redirect following and no cookie jar.
	reader := bufio.NewReader(io.LimitReader(secure, 32768))
	if _, err := reader.Peek(1); err != nil {
		v.Issue = "等待首字节超时或连接中断"
		return
	}
	v.First = elapsed(phase)
	resp, err := http.ReadResponse(reader, req)
	if err != nil {
		v.Issue = "响应头异常或过大"
		return
	}
	v.Code = resp.StatusCode
	if action == "exit" {
		if v.Code == 200 {
			v.IP, v.Region = readTrace(resp.Body)
		}
		if v.IP == "" {
			v.Issue = "未取得有效出口 IP"
		}
	}
	return
}
