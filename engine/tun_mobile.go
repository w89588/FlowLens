//go:build android || (linux && ohos)

package engine

import (
	"errors"
	"syscall"

	"github.com/metacubex/mihomo/component/process"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/listener/sing_tun"
	"github.com/metacubex/mihomo/tunnel"
)

func (e *Engine) Attach(fd int) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.listener == nil {
		syscall.Close(fd)
		return errors.New("请先启动代理")
	}
	if e.tunActive() {
		syscall.Close(fd)
		return errors.New("VPN 已开启")
	}
	opts := e.tunOptions()
	opts.AutoRoute = false
	opts.RouteExcludeAddress = nil // The OS already applied the inclusion routes.
	opts.AutoDetectInterface = false
	opts.FileDescriptor = fd
	t, err := sing_tun.New(opts, tunnel.Tunnel)
	if err != nil {
		return err
	}
	e.platform.tun = t
	return nil
}
func (e *Engine) Detach() { e.mu.Lock(); defer e.mu.Unlock(); _ = e.setTun(false) }
func SetResolver(f func(string, string, int32) string) {
	process.DefaultPackageNameResolver = func(m *C.Metadata) (string, error) {
		// Captured HTTP requests can dial again from a clone of the same
		// inbound metadata. The original socket may already have closed.
		if m.Process != "" {
			return m.Process, nil
		}
		if m.RawSrcAddr == nil || m.RawDstAddr == nil {
			return "", process.ErrInvalidNetwork
		}
		var proto int32
		switch m.NetWork {
		case C.TCP:
			proto = syscall.IPPROTO_TCP
		case C.UDP:
			proto = syscall.IPPROTO_UDP
		default:
			return "", process.ErrInvalidNetwork
		}
		name := f(m.RawSrcAddr.String(), m.RawDstAddr.String(), proto)
		if name == "" {
			return "", process.ErrNotFound
		}
		return name, nil
	}
}
