package engine

import (
	"context"
	"net/netip"
	"slices"
	"strings"
	"time"

	"github.com/metacubex/mihomo/component/iface"
	"github.com/metacubex/mihomo/dns"
)

// A passive observation, never an internet reachability claim. The default
// route and DNS fingerprint remain in memory and are not returned to the UI.
type linkObservation struct {
	scene                   [32]byte
	manual                  bool
	known, online, external bool
	kind                    string
	preferredIPv4           string
	identity                [32]byte
}

type reconnectState struct {
	last      linkObservation
	observed  bool
	changes   int
	lastFlush time.Time
	timer     startupRetry
}

type linkReport struct {
	Kind      string `json:"kind"`
	Status    string `json:"status"`
	Changes   int    `json:"changes"`
	Refreshed int64  `json:"refreshed,omitempty"`
	Waiting   bool   `json:"waiting"`
	Attempts  int    `json:"attempts"`
}

func (l *reconnectState) report() linkReport {
	r := linkReport{Kind: l.last.kind, Status: "暂未获取", Changes: l.changes, Waiting: l.timer.armed(), Attempts: l.timer.used}
	if l.last.known {
		if l.last.online {
			r.Status = "默认网络可用"
		} else {
			r.Status = "等待网络连接"
		}
	}
	if !l.lastFlush.IsZero() {
		r.Refreshed = l.lastFlush.UnixMilli()
	}
	return r
}

// The retry budget is only for an interrupted, explicitly authorized startup.
// A later wake, manual dismiss, failed stop or lost VPN can never re-arm it.
type startupRetry struct {
	due  time.Time
	used int
}

var startupBackoff = []time.Duration{3 * time.Second, 10 * time.Second, 25 * time.Second, 60 * time.Second}

func (r *startupRetry) arm(now time.Time) { *r = startupRetry{due: now.Add(startupBackoff[0])} }
func (r *startupRetry) cancel()           { *r = startupRetry{} }
func (r *startupRetry) armed() bool       { return !r.due.IsZero() }
func (r *startupRetry) take(now time.Time, onlineTransition bool) bool {
	if !r.armed() || (!onlineTransition && now.Before(r.due)) {
		return false
	}
	r.used++
	if r.used >= len(startupBackoff) {
		r.due = time.Time{}
	} else {
		r.due = now.Add(startupBackoff[r.used])
	}
	return true
}

func (l *reconnectState) observe(now time.Time, next linkObservation, force bool) bool {
	if !next.known {
		return false
	}
	changed := l.observed && l.last != next
	if changed {
		l.changes++
	}
	l.last, l.observed = next, true
	if !changed && (!force || !l.lastFlush.IsZero() && now.Sub(l.lastFlush) < 3*time.Second) {
		return false
	}
	l.lastFlush = now
	return true
}

// Engine.mu serializes profile changes and adapter lifetime. Rebuild DNS
// transports for subsequent requests only. Do not drop user TCP sessions,
// fake-IP mappings or the OS VPN descriptor and never switch the entry here.
func (e *Engine) observeLink(now time.Time, next linkObservation, force bool) {
	if e.lifecycle != nil && e.lifecycle.Err() != nil {
		return
	}
	e.health.scenes.observe(now, next, e.library)
	if e.health.link.observe(now, next, force) {
		iface.FlushCache()
		// The pinned core includes policy-only upstreams, bootstrap caches and
		// the desktop system nameserver list in ClearAll.
		dns.ClearAll()
	}
}

func (e *Engine) startReconnect(ctx context.Context) {
	e.mu.Lock()
	e.loadScenes()
	e.health.scenes.observe(time.Now(), e.health.link.last, e.library)
	e.mu.Unlock()
	e.watchLink(ctx)
}

// Only literal system-assigned addresses reach the DNS client. Never point
// the resolver back at our own gateway or the service's virtual interface.
func underlayServers(value string) []string {
	if len(value) > 2048 {
		return nil
	}
	var out []string
	v4 := netip.MustParsePrefix("172.22.44.0/30")
	v6 := netip.MustParsePrefix("fd42:7072::/126")
	for _, s := range strings.Fields(value) {
		a, err := netip.ParseAddr(s)
		if err != nil || a.Zone() != "" {
			continue
		}
		a = a.Unmap()
		if !a.IsGlobalUnicast() || v4.Contains(a) || v6.Contains(a) {
			continue
		}
		address := netip.AddrPortFrom(a, 53).String()
		if !slices.Contains(out, address) {
			out = append(out, address)
		}
		if len(out) == 8 {
			break
		}
	}
	return out
}
