//go:build !android && !ohos

package engine

import (
	"errors"
	"net"
	"net/netip"
)

func localIPs(_ bool) ([]netip.Addr, error) {
	items, err := net.InterfaceAddrs()
	if err != nil {
		return nil, errors.New("无法读取本机网卡，请检查网络连接后重试")
	}
	out := make([]netip.Addr, 0, len(items))
	for _, item := range items {
		if n, ok := item.(*net.IPNet); ok {
			if a, ok := netip.AddrFromSlice(n.IP); ok {
				out = append(out, a.Unmap())
			}
		}
	}
	return out, nil
}
