package engine

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"slices"
	"strings"
	"sync/atomic"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

type linkAdapter struct {
	network          windows.GUID
	index            uint32
	metric4, metric6 uint32
	kind, signature  string
	privateIPv4      string
	tunnel, ours     bool
}
type linkRoute struct {
	index, metric uint32
	ipv6          bool
	bits          uint8
	gateway       windows.RawSockaddrInet
}

// Track the effective IPv4 and IPv6 defaults independently, ignoring Procs'
// own routes. Split-default routes from another VPN inhibit automatic takeover.
func selectLink(adapters map[uint32]linkAdapter, routes []linkRoute, ownTun bool) linkObservation {
	snapshot := linkObservation{known: true}
	var cost [2]uint64
	var best [2]uint32
	var chosen [2]string
	var gateways [2]windows.RawSockaddrInet
	var bestLAN uint64
	for _, a := range adapters {
		if a.ours && !ownTun || a.tunnel && !a.ours {
			snapshot.external = true
		}
	}
	for _, r := range routes {
		a, ok := adapters[r.index]
		if !ok || a.ours {
			continue
		}
		if r.bits == 1 {
			snapshot.external = true
		}
		if r.bits != 0 {
			continue
		}
		family, metric := 0, a.metric4
		if r.ipv6 {
			family, metric = 1, a.metric6
		}
		score := uint64(r.metric) + uint64(metric)
		if !r.ipv6 && !a.tunnel && a.privateIPv4 != "" && (snapshot.preferredIPv4 == "" || score < bestLAN) {
			snapshot.preferredIPv4, bestLAN = a.privateIPv4, score
		}
		if best[family] != 0 && (score > cost[family] || score == cost[family] && r.index >= best[family]) {
			continue
		}
		cost[family], best[family] = score, r.index
		gateways[family] = r.gateway
		chosen[family] = fmt.Sprint(r.index, "/", r.gateway, "/", a.signature)
	}
	for family, idx := range best {
		if idx != 0 {
			snapshot.online = true
			snapshot.kind = adapters[idx].kind
			if guid := adapters[idx].network; guid != (windows.GUID{}) {
				snapshot.scene = sha256.Sum256([]byte(fmt.Sprint("windows:", guid.String(), ":", snapshot.kind, ":", gateways[family])))
			}
			break
		}
	}
	snapshot.identity = sha256.Sum256([]byte(chosen[0] + "|" + chosen[1]))
	return snapshot
}

func readLink(ownTun bool) linkObservation {
	var size uint32 = 16 << 10
	var head *windows.IpAdapterAddresses
	for i := 0; i < 4 && size > 0 && size <= 8<<20; i++ {
		b := make([]byte, size)
		addr := (*windows.IpAdapterAddresses)(unsafe.Pointer(&b[0]))
		err := windows.GetAdaptersAddresses(windows.AF_UNSPEC, windows.GAA_FLAG_SKIP_ANYCAST|windows.GAA_FLAG_SKIP_MULTICAST, 0, addr, &size)
		if err == windows.ERROR_BUFFER_OVERFLOW {
			continue
		}
		if err == windows.ERROR_NO_DATA {
			return linkObservation{known: true}
		}
		if err != nil {
			return linkObservation{}
		}
		head = addr
		break
	}
	if head == nil {
		return linkObservation{}
	}
	adapters := map[uint32]linkAdapter{}
	for a := head; a != nil; a = a.Next {
		if a.OperStatus != windows.IfOperStatusUp || a.IfType == windows.IF_TYPE_SOFTWARE_LOOPBACK {
			continue
		}
		label := windows.UTF16PtrToString(a.FriendlyName)
		fields := strings.ToLower(label + " " + windows.UTF16PtrToString(a.Description))
		u := linkAdapter{network: a.NetworkGuid, index: a.IfIndex, metric4: a.Ipv4Metric, metric6: a.Ipv6Metric, kind: "其他网络", ours: strings.EqualFold(label, "Procs")}
		switch a.IfType {
		case windows.IF_TYPE_IEEE80211:
			u.kind = "Wi-Fi"
		case windows.IF_TYPE_ETHERNET_CSMACD:
			u.kind = "以太网"
		case 243, 244:
			u.kind = "移动网络"
		case windows.IF_TYPE_PPP, windows.IF_TYPE_TUNNEL:
			u.tunnel = true
		}
		for _, marker := range []string{"wintun", "tap-windows", "wireguard", "vpn", "tun adapter"} {
			if strings.Contains(fields, marker) {
				u.tunnel = true
				break
			}
		}
		if u.tunnel {
			u.kind = "隧道或 VPN"
		}
		var ips, dns []string
		for ip := a.FirstUnicastAddress; ip != nil; ip = ip.Next {
			if v := ip.Address.IP(); v != nil && !v.IsLinkLocalUnicast() {
				ips = append(ips, v.String())
				if v.To4() != nil && v.IsPrivate() && u.privateIPv4 == "" {
					u.privateIPv4 = v.String()
				}
			}
		}
		slices.Sort(ips)
		for server := a.FirstDnsServerAddress; server != nil; server = server.Next {
			if v := server.Address.IP(); v != nil {
				dns = append(dns, v.String())
			}
		}
		u.signature = fmt.Sprint(a.Luid, ips, dns)
		if a.IfIndex != 0 {
			adapters[a.IfIndex] = u
		}
		if a.Ipv6IfIndex != 0 {
			adapters[a.Ipv6IfIndex] = u
		}
	}
	var table *windows.MibIpForwardTable2
	if windows.GetIpForwardTable2(windows.AF_UNSPEC, &table) != nil || table == nil {
		return linkObservation{}
	}
	defer windows.FreeMibTable(unsafe.Pointer(table))
	var routes []linkRoute
	for _, row := range table.Rows() {
		if row.Loopback != 0 || row.DestinationPrefix.PrefixLength > 1 {
			continue
		}
		routes = append(routes, linkRoute{row.InterfaceIndex, row.Metric, row.DestinationPrefix.Prefix.Family == windows.AF_INET6, row.DestinationPrefix.PrefixLength, row.NextHop})
	}
	return selectLink(adapters, routes, ownTun)
}

// One process-wide callback, like the kernel itself. Never run Go networking
// work on a Windows notification thread or retain pointers to native rows.
type linkInbox struct{ changed chan struct{} }

var latestLink atomic.Pointer[linkInbox]
var notifyLink = windows.NewCallback(func(_, _, _ uintptr) uintptr {
	if inbox := latestLink.Load(); inbox != nil {
		select {
		case inbox.changed <- struct{}{}:
		default:
		}
	}
	return 0
})

func (e *Engine) watchLink(ctx context.Context) {
	inbox := &linkInbox{changed: make(chan struct{}, 1)}
	latestLink.Store(inbox)
	go func() {
		defer latestLink.CompareAndSwap(inbox, nil)
		var routes, adapters windows.Handle
		if windows.NotifyRouteChange2(windows.AF_UNSPEC, notifyLink, nil, false, &routes) == nil {
			defer windows.CancelMibChangeNotify2(routes)
		}
		if windows.NotifyIpInterfaceChange(windows.AF_UNSPEC, notifyLink, nil, false, &adapters) == nil {
			defer windows.CancelMibChangeNotify2(adapters)
		}
		// Poll infrequently as a fallback for a missed notification, and for
		// DNS-only changes on adapters whose route metrics stayed unchanged.
		tick := time.NewTimer(0)
		defer tick.Stop()
		pending := false
		for {
			select {
			case <-ctx.Done():
				return
			case <-inbox.changed:
				if !pending {
					tick.Reset(750 * time.Millisecond)
					pending = true
				}
			case <-tick.C:
				pending = false
				e.mu.Lock()
				if ctx.Err() != nil {
					e.mu.Unlock()
					return
				}
				e.pollNetwork(time.Now(), false)
				wait := 30 * time.Second
				if r := &e.health.link.timer; r.armed() {
					wait = min(wait, max(time.Until(r.due), time.Second))
				}
				e.mu.Unlock()
				tick.Reset(wait)
			}
		}
	}()
}

func (e *Engine) canAutoResume() bool {
	r := &e.resident
	return r.prefs.Remember && r.prefs.Running && (r.prefs.Entry == "system" || r.prefs.Entry == "tun") &&
		!r.portConflict && !r.displaced && !r.recovery && !r.stopPending && e.warning == "" && e.listener == nil && !e.tunActive() && !e.platform.system
}

var errLinkUnavailable = errors.New("默认网络暂不可用，未自动接管网络入口")
var errOtherTunnel = errors.New("检测到其他隧道或 VPN，未自动接管。请检查网络后手动选择入口。")

func (e *Engine) checkResumeLink(s linkObservation) error {
	if s.external {
		return errOtherTunnel
	}
	if !s.known || !s.online {
		return errLinkUnavailable
	}
	return nil
}

func (e *Engine) pollNetwork(now time.Time, force bool) {
	s := readLink(e.tunActive())
	e.handleObservation(now, s, force)
}

func (e *Engine) handleObservation(now time.Time, s linkObservation, force bool) {
	l, r := &e.health.link, &e.resident
	restored := s.online && s.known && (!l.last.online || !l.last.known)
	e.observeLink(now, s, force)
	if force || restored {
		e.reconcileSystem()
	}
	if !l.timer.armed() {
		return
	}
	if !e.canAutoResume() || !r.retry || e.lifecycle != nil && e.lifecycle.Err() != nil {
		l.timer.cancel()
		return
	}
	if !l.timer.take(now, restored) {
		return
	}
	if err := e.checkResumeLink(s); err != nil {
		if errors.Is(err, errOtherTunnel) {
			l.timer.cancel()
			r.retry = false
			r.recordError(err)
		}
		if !l.timer.armed() && r.retry {
			r.message = "网络仍不可用，已停止自动重试。网络恢复后可手动重试。"
		}
		return
	}
	l.timer.cancel()
	if err := e.resumeRemembered(); err != nil {
		r.recordError(err)
		r.retry = !r.displaced
		return
	}
	r.message = ""
	r.retry = false
}

func (e *Engine) sceneLinkCurrent() bool {
	now := readLink(e.tunActive())
	return now.known && now.online && !now.external && now.scene == e.health.scenes.current
}
func (e *Engine) sceneProxySafe() bool {
	r := &e.resident
	if r.displaced || r.stopPending || r.recovery {
		return false
	}
	if e.platform.system {
		owned, err := e.checkSystemOwnership()
		return err == nil && owned
	}
	v, err := e.proxyStore().read()
	if err != nil {
		return false
	}
	pac := v.Values["AutoConfigURL"]
	return (v.Enabled == nil || *v.Enabled == 0) && (pac == nil || strings.TrimSpace(*pac) == "")
}
