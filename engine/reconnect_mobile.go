//go:build android || (linux && ohos)

package engine

import (
	"context"
	"encoding/binary"
	"time"

	"github.com/metacubex/mihomo/dns"
)

// The mobile host's default network callback is authoritative. Do not query
// netlink or try to acquire a VPN from the engine on this platform.
func (e *Engine) watchLink(_ context.Context) {}

// UpdateUnderlay is called by the in-process mobile bridge only. No HTTP
// endpoint can supply DNS servers. The system resolver remains separate from
// the user's Mihomo policy, proxy and fallback nameservers.
func (e *Engine) UpdateUnderlay(kind string, online bool, servers string, revision int32, scene string) {
	name := map[string]string{"wifi": "Wi-Fi", "cellular": "移动网络", "ethernet": "以太网", "vpn": "其他 VPN", "other": "其他网络"}[kind]
	if name == "" {
		online = false
	}
	var addresses []string
	if online && kind != "vpn" {
		addresses = underlayServers(servers)
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.lifecycle == nil || e.lifecycle.Err() != nil {
		return
	}
	var id [32]byte
	binary.LittleEndian.PutUint32(id[:], uint32(revision))
	dns.UpdateSystemDNS(addresses)
	e.dashboard.cacheMu.Lock()
	e.dashboard.expires = time.Time{}
	e.dashboard.cacheMu.Unlock()
	v := linkObservation{known: true, online: online, identity: id, kind: name, external: kind == "vpn"}
	if online && (kind == "wifi" || kind == "ethernet") {
		v.scene, v.manual = decodeAndroidScene(scene)
	}
	e.observeLink(time.Now(), v, true)
}

func (e *Engine) sceneLinkCurrent() bool {
	v := e.health.link.last
	return v.known && v.online && !v.external && v.scene == e.health.scenes.current
}
func (e *Engine) sceneProxySafe() bool { return true }
