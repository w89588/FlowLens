package engine

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/mintfog/sniffy/capture/types"
)

type Capture struct {
	ProfileID string   `json:"profileId,omitempty"`
	Mode      string   `json:"mode"`
	Apps      []string `json:"apps"`
	Hosts     []string `json:"hosts"`
	Decrypt   []string `json:"decrypt,omitempty"` // v0.1 clients only
}

func hostMatch(name string, filters []string) bool {
	name = strings.ToLower(strings.TrimSuffix(name, "."))
	for _, filter := range filters {
		f := strings.TrimSpace(strings.ToLower(filter))
		if f != "" && (name == f || (strings.HasPrefix(f, "*.") && (name == f[2:] || strings.HasSuffix(name, f[1:])))) {
			return true
		}
	}
	return false
}

func (c Capture) matches(m *C.Metadata) bool {
	if c.Mode == "all" {
		return true
	}
	if c.Mode != "scope" || len(c.Hosts)+len(c.Apps) == 0 {
		return false
	}
	app := len(c.Apps) == 0
	for _, a := range c.Apps {
		if a != "" && (strings.EqualFold(a, m.Process) || strings.EqualFold(a, m.ProcessPath)) {
			app = true
		}
	}
	return app && (len(c.Hosts) == 0 || hostMatch(m.Host, c.Hosts) || hostMatch(m.SniffHost, c.Hosts) || hostMatch(m.DstIP.String(), c.Hosts))
}

type Route struct {
	Host     string   `json:"host,omitempty"`
	IP       string   `json:"ip,omitempty"`
	Policy   string   `json:"policy,omitempty"`
	Protocol string   `json:"protocol"`
	ID       uint64   `json:"id"`
	Flow     string   `json:"flow,omitempty"`
	Process  string   `json:"process"`
	Target   string   `json:"target"`
	Source   string   `json:"source"`
	Rule     string   `json:"rule"`
	Chain    []string `json:"chain"`
	At       int64    `json:"at"`
	Error    string   `json:"error,omitempty"`
	TLS      string   `json:"tls,omitempty"`
	Capture  bool     `json:"capture"`
}
type history struct {
	notify  func(change)
	mu      sync.Mutex
	entries []Route
	next    atomic.Uint64
}

func (h *history) add(r Route) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.addLocked(r)
}

func (h *history) addLocked(r Route) {
	if len(h.entries) >= 3000 {
		h.entries = append([]Route(nil), h.entries[500:]...)
	}
	h.entries = append(h.entries, r)
	if h.notify != nil {
		h.notify(change{Kind: "route", Row: r})
	}
}
func (h *history) list(n int) []Route {
	h.mu.Lock()
	defer h.mu.Unlock()
	out := make([]Route, 0, min(n, len(h.entries)))
	for i := len(h.entries) - 1; i >= 0 && len(out) < n; i-- {
		out = append(out, h.entries[i])
	}
	return out
}
func (h *history) clear() {
	h.mu.Lock()
	h.entries = nil
	if h.notify != nil {
		h.notify(change{Kind: "reset"})
	}
	h.mu.Unlock()
}

type endpoint string

func (a endpoint) String() string  { return string(a) }
func (a endpoint) Network() string { return "tcp" }

type source struct {
	endpoint
	md         *C.Metadata
	id         uint64
	diag       *tlsDiagnostics
	androidTun bool
	link       *captureLink
}
type incoming struct {
	net.Conn
	src source
	dst endpoint
}

func (c incoming) LocalAddr() net.Addr  { return c.dst }
func (c incoming) RemoteAddr() net.Addr { return c.src }

var privateExpansions = func() map[string]string {
	result := map[string]string{}
	for typ, label := range map[string]string{"IPCIDR": "GEOIP PRIVATE", "SrcIPCIDR": "SRC-GEOIP PRIVATE"} {
		var terms []string
		for _, p := range strings.Fields(privatePrefixes) {
			terms = append(terms, "("+typ+","+p+")")
		}
		result["("+strings.Join(terms, " || ")+")"] = label
	}
	return result
}()

func record(id uint64, m *C.Metadata, r C.Rule) Route {
	v := Route{ID: id, Protocol: m.NetWork.String(), At: time.Now().UnixMilli(), Target: m.RemoteAddress(), Process: m.Process, Source: net.JoinHostPort(m.SrcIP.String(), strconv.Itoa(int(m.SrcPort))), Rule: tunnel.Mode().String()}
	v.Host = m.RuleHost()
	if m.DstIP.IsValid() {
		v.IP = m.DstIP.String()
	}
	if r != nil {
		v.Policy = r.Adapter()
		v.Rule = strings.TrimSpace(r.RuleType().String() + " " + r.Payload())
		if r.RuleType() == C.OR {
			if label, ok := privateExpansions[r.Payload()]; ok {
				v.Rule = label
			}
		}
	}
	return v
}

func (e *Engine) inspect(conn net.Conn, m *C.Metadata, p C.Proxy, r C.Rule) bool {
	id := e.history.next.Add(1)
	row := record(id, m, r)
	row.Chain = []string{p.Name()}
	if e.isOwn(m.RemoteAddress()) {
		row.Error = "已阻止代理回环"
		e.history.add(row)
		return true
	}
	if p.Type() == C.Reject || p.Type() == C.RejectDrop {
		row.Error = "REJECT"
		e.history.add(row)
		return true
	}
	c := e.capture.Load()
	if c == nil || !c.matches(m) {
		return false
	}
	row.Capture = true
	e.history.add(row)
	e.liveMu.Lock()
	if e.capture.Load() != c {
		e.liveMu.Unlock()
		return false
	}
	e.live[id] = conn
	e.liveMu.Unlock()
	defer func() { e.liveMu.Lock(); delete(e.live, id); e.liveMu.Unlock() }()
	src := source{
		endpoint: endpoint(row.Source), md: m.Clone(), id: id, diag: &e.diagnostics,
		link:       &captureLink{history: &e.history, entry: row},
		androidTun: runtime.GOOS == "android" && m.Type == C.TUN,
	}
	e.app.Engine.Listener().ServeTransparent(incoming{conn, src, endpoint(row.Target)})
	return true
}

func (e *Engine) isOwn(address string) bool {
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		return true
	}
	n, _ := strconv.Atoi(port)
	if int32(n) != e.proxyPort.Load() && int32(n) != e.apiPort.Load() && int32(n) != e.pairPort.Load() {
		return false
	}
	ip := net.ParseIP(host)
	if strings.EqualFold(host, "localhost") || ip != nil && (ip.IsLoopback() || ip.IsUnspecified()) {
		return true
	}
	if target, ok := netip.AddrFromSlice(ip); ok {
		addrs, _ := localIPs(false)
		for _, a := range addrs {
			if a == target.Unmap() {
				return true
			}
		}
	}
	return false
}

// Dial only through the selected adapter, never back through a local proxy listener.
func (e *Engine) dial(ctx context.Context, network, address string) (net.Conn, error) {
	return e.routedDial(ctx, network, address, true)
}

// Subscription and update downloads follow the user's rules but are not captures.
func (e *Engine) maintenanceDial(ctx context.Context, network, address string) (net.Conn, error) {
	return e.routedDial(ctx, network, address, false)
}

func (e *Engine) routedDial(ctx context.Context, network, address string, report bool) (net.Conn, error) {
	if e.isOwn(address) {
		return nil, errors.New("已阻止代理回环")
	}
	o := types.GetOrigin(ctx)
	src, ok := o.Addr.(source)
	md := &C.Metadata{NetWork: C.TCP, Type: C.INNER, Process: "FlowLens"}
	id := e.history.next.Add(1)
	if ok {
		md = src.md.Clone()
		// Do not look up the Android socket owner again during a later
		// request. The client may have closed and the port been reused.
		md.RawSrcAddr = nil
		id = src.id
	}
	// For a transparent request, Host/SNI may be an alias known only to
	// the app. Reuse the actual destination and the sniffed rule host only
	// when Sniffy confirms this is still the original request authority.
	if ok && strings.EqualFold(types.PinnedDialAddr(ctx, address), md.RemoteAddress()) {
		if !strings.EqualFold(address, md.RemoteAddress()) && e.isOwn(md.RemoteAddress()) {
			return nil, errors.New("已阻止代理回环")
		}
	} else {
		md.DstIP = netip.Addr{}
		md.DstGeoIP = nil
		md.DstIPASN = ""
		md.SniffHost = ""
		md.RawDstAddr = nil
		md.DNSMode = 0
		if err := md.SetRemoteAddress(address); err != nil {
			return nil, err
		}
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	ctx = lookupTrace(ctx, md.Host)
	conn, rule, err := tunnel.ProcsDial(ctx, md)
	if !report {
		return conn, err
	}
	row := record(id, md, rule)
	row.Flow = o.Flow
	row.Capture = true
	if err != nil {
		row.Error = err.Error()
	} else {
		row.Chain = append([]string(nil), conn.Chains()...)
	}
	e.history.add(row)
	return conn, err
}

func (e *Engine) setCapture(c Capture) error {
	if err := e.checkAppScope(c); err != nil {
		return err
	}
	if c.Mode != "off" && c.Mode != "scope" && c.Mode != "all" {
		return errors.New("无效抓包模式")
	}
	if c.Mode == "scope" && len(c.Apps)+len(c.Hosts) == 0 {
		return errors.New("请指定进程或域名")
	}
	settings := e.https
	if c.Decrypt != nil && c.Mode != "off" {
		// Older clients sent the explicit allowlist alongside the capture mode.
		settings = HTTPSSettings{Enabled: len(c.Decrypt) > 0, Mode: "allow", Allow: c.Decrypt}
		var err error
		settings, err = settings.normalized()
		if err != nil {
			return err
		}
	}
	c.Decrypt = nil
	return e.applyCapture(c, settings)
}

func (e *Engine) applyCapture(c Capture, settings HTTPSSettings) error {
	e.liveMu.Lock()
	defer e.liveMu.Unlock()
	enabled := settings.Enabled && c.Mode != "off"
	previous := e.capture.Load()
	e.capture.Store(&Capture{Mode: "off"})
	for _, conn := range e.live {
		_ = conn.Close()
	}
	if err := e.app.Engine.SetDecryptScope(enabled, settings.Mode, settings.Allow, settings.Deny); err != nil {
		e.capture.Store(previous)
		return err
	}
	// Trust is client-specific. The transparent gate controls whether to try
	// decryption; the CA status endpoint reports actual device trust separately.
	e.app.Engine.SetTransparentCATrusted(enabled)
	e.https = settings
	e.capture.Store(&c)
	return nil
}
