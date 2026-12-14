package engine

import (
	"context"
	"crypto/tls"
	"io"
	"maps"
	"net/http/httptrace"
	"net/netip"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mihomo/component/dialer"
)

// Timings are short-lived and keyed by request, not by a possibly reused TCP connection.
type requestTimings struct {
	mu    sync.Mutex
	byID  map[string]*requestClock
	order []string
}
type requestClock struct {
	mu               sync.Mutex
	values           map[string]any
	tls, sent, first time.Time
	starts           map[string]time.Time
}
type clockKey struct{}

func (h *requestTimings) clear() {
	h.mu.Lock()
	h.byID = nil
	h.order = nil
	h.mu.Unlock()
}
func (h *requestTimings) snapshot(id string) map[string]any {
	h.mu.Lock()
	c := h.byID[id]
	h.mu.Unlock()
	if c == nil {
		return map[string]any{}
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	return maps.Clone(c.values)
}
func ms(d time.Duration) float64 { return float64(d.Microseconds()) / 1000 }
func (h *requestTimings) trace(ctx context.Context, id string) context.Context {
	c := &requestClock{values: map[string]any{}, starts: map[string]time.Time{}}
	h.mu.Lock()
	if h.byID == nil {
		h.byID = map[string]*requestClock{}
	}
	if _, exists := h.byID[id]; !exists {
		if len(h.order) >= 1500 {
			delete(h.byID, h.order[0])
			h.order = h.order[1:]
		}
		h.order = append(h.order, id)
	}
	h.byID[id] = c
	h.mu.Unlock()
	tr := &httptrace.ClientTrace{
		ConnectStart: func(network, addr string) {
			if !strings.HasPrefix(network, "tcp") {
				return
			}
			c.mu.Lock()
			defer c.mu.Unlock()
			c.starts[addr] = time.Now()
		},
		ConnectDone: func(network, addr string, err error) {
			c.mu.Lock()
			defer c.mu.Unlock()
			if t, ok := c.starts[addr]; ok {
				if err == nil {
					c.values["tcp"] = ms(time.Since(t))
					delete(c.values, "failed")
				} else if c.values["tcp"] == nil {
					c.values["failed"] = "TCP 连接"
				}
				delete(c.starts, addr)
			}
		},
		TLSHandshakeStart: func() { c.mu.Lock(); c.tls = time.Now(); c.mu.Unlock() },
		TLSHandshakeDone: func(st tls.ConnectionState, err error) {
			c.mu.Lock()
			defer c.mu.Unlock()
			if !c.tls.IsZero() {
				c.values["tls"] = ms(time.Since(c.tls))
			}
			if err != nil {
				c.values["failed"] = "TLS 握手"
				return
			}
			delete(c.values, "failed")
			c.values["tlsVersion"] = tls.VersionName(st.Version)
		},
		WroteRequest: func(i httptrace.WroteRequestInfo) {
			c.mu.Lock()
			defer c.mu.Unlock()
			if i.Err != nil {
				c.values["failed"] = "发送请求"
				return
			}
			delete(c.values, "failed")
			c.sent = time.Now()
		},
		GotFirstResponseByte: func() {
			c.mu.Lock()
			defer c.mu.Unlock()
			c.first = time.Now()
			if !c.sent.IsZero() {
				c.values["ttfb"] = ms(c.first.Sub(c.sent))
			}
		},
	}
	return httptrace.WithClientTrace(context.WithValue(ctx, clockKey{}, c), tr)
}

func lookupTrace(ctx context.Context, host string) context.Context {
	c, _ := ctx.Value(clockKey{}).(*requestClock)
	if c == nil || host == "" {
		return ctx
	}
	return dialer.WithFlowLensLookup(ctx, func(name string, ips []netip.Addr, d time.Duration, err error) {
		// Don't mistake a proxy server's IP or resolver bootstrap traffic for the destination.
		if !strings.EqualFold(host, name) {
			return
		}
		c.mu.Lock()
		defer c.mu.Unlock()
		c.values["dns"] = ms(d)
		if err != nil {
			c.values["failed"] = "DNS 解析"
			return
		}
		addresses := []string{}
		for _, ip := range ips {
			if ip.IsValid() && len(addresses) < 16 {
				addresses = append(addresses, ip.String())
			}
		}
		c.values["ips"] = addresses
	})
}

type timedBody struct {
	io.ReadCloser
	clock *requestClock
}

func (b timedBody) Read(p []byte) (int, error) {
	n, err := b.ReadCloser.Read(p)
	if err != nil {
		c := b.clock
		c.mu.Lock()
		if err == io.EOF {
			if !c.first.IsZero() && c.values["download"] == nil {
				c.values["download"] = ms(time.Since(c.first))
			}
		} else {
			c.values["failed"] = "接收响应"
		}
		c.mu.Unlock()
	}
	return n, err
}
func traceBody(ctx context.Context, body io.ReadCloser) io.ReadCloser {
	c, _ := ctx.Value(clockKey{}).(*requestClock)
	if c == nil || body == nil {
		return body
	}
	return timedBody{body, c}
}
func (h *requestTimings) failed(id string) {
	h.mu.Lock()
	c := h.byID[id]
	h.mu.Unlock()
	if c == nil {
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.values["failed"] != nil {
		return
	}
	switch {
	case !c.first.IsZero():
		c.values["failed"] = "接收或转发响应"
	case !c.sent.IsZero():
		c.values["failed"] = "等待首字节"
	default:
		c.values["failed"] = "路由或建连"
	}
}
