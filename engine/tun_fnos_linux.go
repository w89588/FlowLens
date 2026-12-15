//go:build fnos

package engine

import (
	"errors"
	"net"
	"net/netip"
	"os"
	"slices"
	"strings"

	LC "github.com/metacubex/mihomo/listener/config"
)

func (e *Engine) linuxTunOptions() (LC.Tun, error) {
	opts := e.tunOptions()
	addrs, err := net.InterfaceAddrs()
	if err != nil {
		return opts, errors.New("无法读取 NAS 直连网段，已取消 TUN 启动")
	}
	var connected []netip.Prefix
	for _, addr := range addrs {
		p, err := netip.ParsePrefix(addr.String())
		if err != nil || p.Bits() == 0 {
			return opts, errors.New("无法识别 NAS 直连网段，已取消 TUN 启动")
		}
		connected = append(connected, p.Masked())
	}
	err = protectNAS(&opts, connected, uint32(os.Getuid()))
	return opts, err
}

// NodeBabyLink's relay and peer addresses can change. Bypass its root-owned
// sockets and forwarded packets, independent of the current relay IP.
func protectNAS(opts *LC.Tun, connected []netip.Prefix, uid uint32) error {
	opts.ExcludeUID = []uint32{0}
	if uid != 0 {
		opts.ExcludeUID = append(opts.ExcludeUID, uid)
	}
	opts.ExcludeInterface = []string{"NodeBabyLink"}
	opts.ExcludeSrcPort = []uint16{22, 5666, 5667}
	for _, cidr := range strings.Fields("10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 224.0.0.0/3 ::1/128 fc00::/7 fe80::/10 ff00::/8") {
		connected = append(connected, netip.MustParsePrefix(cidr))
	}
	for _, p := range connected {
		if !slices.Contains(opts.RouteExcludeAddress, p) {
			opts.RouteExcludeAddress = append(opts.RouteExcludeAddress, p)
		}
	}
	// The desktop default 172.22.44.1 can overlap a Docker bridge.
	for _, family := range []struct {
		address *[]netip.Prefix
		choices string
	}{
		{&opts.Inet4Address, "192.0.2.1/30 198.51.100.1/30 203.0.113.1/30"},
		{&opts.Inet6Address, "2001:db8:7072::1/126 2001:db8:7073::1/126"},
	} {
		var selected netip.Prefix
		for _, cidr := range strings.Fields(family.choices) {
			p := netip.MustParsePrefix(cidr)
			if !slices.ContainsFunc(connected, p.Overlaps) {
				selected = p
				break
			}
		}
		if !selected.IsValid() {
			return errors.New("TUN 地址与 NAS 直连网段冲突，已取消启动")
		}
		*family.address = []netip.Prefix{selected}
	}
	return nil
}
