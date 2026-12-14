package engine

import (
	"container/list"
	"net"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Only the most recent TLS outcome for each connection is kept. A client
// preconnect is not a decrypted HTTP request, and an origin failure supersedes
// the earlier handshake result. Never retain raw errors, headers, URLs or keys.
const tlsDiagnosticLimit = 500

type tlsDiagnostic struct {
	Process string `json:"process,omitempty"`
	At      int64  `json:"at"`
	Host    string `json:"host"`
	Code    string `json:"code"`
	Reason  string `json:"reason"`
	route   uint64
}

type tlsDiagnostics struct {
	notify         func(change)
	mu             sync.Mutex
	recent         list.List
	byRoute        map[uint64]*list.Element
	clearedThrough uint64
}

var tlsReasons = map[string]string{
	"disabled":         "HTTPS 解密已关闭，透传",
	"out_of_scope":     "域名不在解密范围内，透传",
	"no_sni":           "客户端未提供 SNI，按 IP 透传",
	"hello_failed":     "无法解析 TLS ClientHello，透传",
	"bypass":           "命中自动直通名单，透传",
	"non_http":         "未使用 HTTP 协议",
	"relay":            "未确认 HTTP 协议，直接中继",
	"https_proxy":      "目标为 HTTPS 代理",
	"issue_failed":     "本地签发站点证书失败",
	"client_rejected":  "客户端拒绝了代理证书",
	"client_handshake": "客户端 TLS 握手失败",
	"client_closed":    "握手后客户端未发送请求就断开",
	"handshake":        "TLS 握手成功，等待 HTTP 请求",
	"decrypted":        "已解密 HTTPS 请求",
	"origin_cert":      "上游服务器证书校验失败",
	"origin_rejected":  "上游服务器返回 TLS 告警",
	"origin_failed":    "已解密，但上游连接或转发失败",
}

// A ClientHello server name comes from the wire. Only display a host and port,
// never a malformed authority containing credentials, a path or control bytes.
func diagnosticHost(authority string) string {
	host, port, err := net.SplitHostPort(authority)
	n, portErr := strconv.ParseUint(port, 10, 16)
	if err != nil || portErr != nil || n == 0 || len(host) == 0 || len(host) > 254 {
		return "未知主机"
	}
	if ip := net.ParseIP(host); ip != nil {
		host = ip.String()
	} else {
		for _, c := range host {
			if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '.' || c == '_' {
				continue
			}
			return "未知主机"
		}
	}
	return net.JoinHostPort(strings.ToLower(host), strconv.Itoa(int(n)))
}

var packageNamePattern = regexp.MustCompile("^[a-zA-Z][a-zA-Z0-9_]*(?:[.][a-zA-Z][a-zA-Z0-9_]*)+$")

// FlowLensTLSOwner scopes client trust decisions to the verified package returned
// by the mobile VPN. Shared UIDs and missing owners use a separate, anonymous bucket.
// Never derive an owner from a request header or a remote client address.
func (s source) FlowLensTLSOwner() (string, bool) {
	if !s.androidTun {
		return "", false
	}
	if s.md != nil && len(s.md.Process) <= 255 && packageNamePattern.MatchString(s.md.Process) {
		return s.md.Process, true
	}
	return "", true
}

// FlowLensTLS is called on the original RemoteAddr by the embedded Sniffy engine.
// Later events inherit the SNI from this connection, not the HTTP Host header.
func (s source) FlowLensTLS(host, code string) {
	d, reason := s.diag, tlsReasons[code]
	if d == nil || reason == "" {
		return
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	if s.id <= d.clearedThrough {
		return
	}
	el := d.byRoute[s.id]
	if el == nil {
		if d.byRoute == nil {
			d.byRoute = make(map[uint64]*list.Element)
		}
		if d.recent.Len() == tlsDiagnosticLimit {
			old := d.recent.Remove(d.recent.Back()).(*tlsDiagnostic)
			delete(d.byRoute, old.route)
		}
		if host == "" && s.md != nil {
			host = s.md.RemoteAddress()
		}
		process, _ := s.FlowLensTLSOwner()
		el = d.recent.PushFront(&tlsDiagnostic{route: s.id, Host: diagnosticHost(host), Process: process})
		d.byRoute[s.id] = el
	} else {
		d.recent.MoveToFront(el)
	}
	row := el.Value.(*tlsDiagnostic)
	row.At, row.Code, row.Reason = time.Now().UnixMilli(), code, reason
	if d.notify != nil {
		d.notify(change{Kind: "tls", Row: map[string]any{"id": s.id, "tls": reason}})
	}
}

func (e *Engine) initDiagnostics() {
	e.diagnostics.byRoute = make(map[uint64]*list.Element)
	e.diagnostics.notify = e.changes.publish
}

func (e *Engine) clearDiagnostics() {
	d := &e.diagnostics
	d.mu.Lock()
	defer d.mu.Unlock()
	// Late callbacks on HTTP/2 streams must not reintroduce cleared hosts.
	d.clearedThrough = e.history.next.Load()
	d.recent.Init()
	clear(d.byRoute)
}

func (e *Engine) diagnosticsList() any {
	d := &e.diagnostics
	d.mu.Lock()
	defer d.mu.Unlock()
	rows := make([]tlsDiagnostic, 0, d.recent.Len())
	for el := d.recent.Front(); el != nil; el = el.Next() {
		rows = append(rows, *el.Value.(*tlsDiagnostic))
	}
	return rows
}

func (e *Engine) annotateTLS(routes []Route) []Route {
	d := &e.diagnostics
	d.mu.Lock()
	defer d.mu.Unlock()
	for i := range routes {
		if el := d.byRoute[routes[i].ID]; el != nil {
			routes[i].TLS = el.Value.(*tlsDiagnostic).Reason
		}
	}
	return routes
}
