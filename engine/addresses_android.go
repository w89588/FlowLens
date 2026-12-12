//go:build android

package engine

import (
	"errors"
	"net/netip"
)

// Android apps cannot reliably enumerate interfaces through routing netlink.
// Register the application-scoped ConnectivityManager bridge before Engine.New.
var readLocalIPs func(bool) string

func SetLocalIPs(read func(bool) string) { readLocalIPs = read }

func localIPs(lanOnly bool) ([]netip.Addr, error) {
	if readLocalIPs == nil {
		return nil, errors.New("请重新启动应用以读取本机网络")
	}
	return parseLocalIPs(readLocalIPs(lanOnly))
}
