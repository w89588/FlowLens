package engine

import (
	"errors"
	"github.com/metacubex/mihomo/component/process"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/listener/sing_tun"
	"github.com/metacubex/mihomo/tunnel"
	"syscall"
)

type platformState struct {
	system bool
	tun    *sing_tun.Listener
}

func checkTunAccess() error { return errors.New("请在手机上授权 VPN") }
func startupEnabled() bool  { return false }
func setStartup(bool) error { return errors.New("登录启动仅适用于 Windows") }

func (e *Engine) setSystem(on bool) error {
	if on {
		return errors.New("Android 使用 VPN")
	}
	return nil
}
func (e *Engine) tunActive() bool { return e.platform.tun != nil }
func (e *Engine) setTun(on bool) error {
	if on {
		return errors.New("请通过 Android 授权开启")
	}
	if t := e.platform.tun; t != nil {
		e.platform.tun = nil
		return t.Close()
	}
	return nil
}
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
