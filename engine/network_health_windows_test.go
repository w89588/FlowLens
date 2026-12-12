package engine

import (
	"errors"
	"golang.org/x/sys/windows"
	"net/netip"
	"testing"
	"unsafe"
)

func TestNetworkHealthWindowsEntry(t *testing.T) {
	s := entryReport{Port: 17891, Entry: "系统代理", Listening: true}
	proxyState(&s, proxyClaim(17891), nil, true)
	if s.Conflict || s.Proxy != "FlowLens 已接管" {
		t.Fatal(s)
	}
	proxyState(&s, proxyClaim(30001), nil, true)
	if !s.Conflict || len(s.Notices) == 0 {
		t.Fatal(s)
	}
	s = entryReport{Port: 17891, Entry: "TUN", Listening: true}
	proxyState(&s, proxyClaim(30001), nil, false)
	if !s.Conflict {
		t.Fatal(s)
	}
	proxyState(&s, previousProxy{}, errors.New("do not expose private settings"), false)
	if s.Proxy != "无法读取当前账户的代理设置" {
		t.Fatal(s.Proxy)
	}
	var p windows.IpAddressPrefix
	p.Prefix.Family = windows.AF_INET
	p.PrefixLength = 24
	(*windows.RawSockaddrInet4)(unsafe.Pointer(&p.Prefix)).Addr = [4]byte{172, 22, 44, 0}
	if winPrefix(p) != netip.MustParsePrefix("172.22.44.0/24") {
		t.Fatal(winPrefix(p))
	}
	p.Prefix.Family = windows.AF_INET6
	p.PrefixLength = 64
	(*windows.RawSockaddrInet6)(unsafe.Pointer(&p.Prefix)).Addr = netip.MustParseAddr("fd42:7072::").As16()
	if winPrefix(p) != netip.MustParsePrefix("fd42:7072::/64") {
		t.Fatal(winPrefix(p))
	}
}
