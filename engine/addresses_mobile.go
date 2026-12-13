//go:build android || (linux && ohos)

package engine

import (
	"errors"
	"net/netip"
)

// Mobile sandboxes cannot reliably enumerate interfaces through netlink.
// Register the platform network bridge before Engine.New.
var readLocalIPs func(bool) string

func SetLocalIPs(read func(bool) string) { readLocalIPs = read }

func localIPs(lanOnly bool) ([]netip.Addr, error) {
	if readLocalIPs == nil {
		return nil, errors.New("请重新启动应用以读取本机网络")
	}
	return parseLocalIPs(readLocalIPs(lanOnly))
}
