//go:build android || (linux && ohos)

package engine

import (
	"errors"
	"net"
	"syscall"
	"testing"

	"github.com/metacubex/mihomo/component/process"
	C "github.com/metacubex/mihomo/constant"
)

func TestMobileConnectionOwner(t *testing.T) {
	original := process.DefaultPackageNameResolver
	t.Cleanup(func() { process.DefaultPackageNameResolver = original })

	src := &net.TCPAddr{IP: net.ParseIP("2001:db8::2"), Port: 1234}
	dst := &net.TCPAddr{IP: net.ParseIP("2001:db8::1"), Port: 443}
	inbound := C.Metadata{Type: C.TUN, NetWork: C.TCP, RawSrcAddr: src, RawDstAddr: dst}
	calls := 0
	owner := "example.phone"
	proto := int32(syscall.IPPROTO_TCP)
	SetResolver(func(local, remote string, protocol int32) string {
		calls++
		if local != "[2001:db8::2]:1234" || remote != "[2001:db8::1]:443" || protocol != proto {
			t.Fatalf("unexpected socket %s -> %s, protocol %d", local, remote, protocol)
		}
		return owner
	})

	filter := Capture{Mode: "scope", Apps: []string{owner}}
	first := inbound.Clone()
	var err error
	if first.Process, err = process.FindPackageName(first); err != nil || !filter.matches(first) {
		t.Fatalf("first lookup %q, %v", first.Process, err)
	}
	owner = "UID 10369"
	if name, err := process.FindPackageName(first.Clone()); err != nil || name != first.Process || calls != 1 {
		t.Fatalf("redial lost owner %q, %v, calls=%d", name, err, calls)
	}
	reused := inbound.Clone()
	if reused.Process, err = process.FindPackageName(reused); err != nil || reused.Process != owner || filter.matches(reused) {
		t.Fatalf("reused socket inherited old package %q, %v", reused.Process, err)
	}
	proto, owner = syscall.IPPROTO_UDP, ""
	udp := inbound.Clone()
	udp.NetWork = C.UDP
	if name, err := process.FindPackageName(udp); !errors.Is(err, process.ErrNotFound) || name != "" {
		t.Fatalf("closed socket %q, %v", name, err)
	}
	udp.RawSrcAddr = nil
	if _, err := process.FindPackageName(udp); !errors.Is(err, process.ErrInvalidNetwork) || calls != 3 {
		t.Fatalf("missing source was queried, %v, calls=%d", err, calls)
	}
}
