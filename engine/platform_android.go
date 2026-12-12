package engine

import (
	"errors"
	"github.com/metacubex/mihomo/component/process"
	C "github.com/metacubex/mihomo/constant"
	LC "github.com/metacubex/mihomo/listener/config"
	"github.com/metacubex/mihomo/listener/sing_tun"
	"github.com/metacubex/mihomo/tunnel"
	"net/netip"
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
	opts := LC.Tun{Enable: true, Device: "Procs", Stack: C.TunGvisor, FileDescriptor: fd, MTU: 1500,
		Inet4Address: []netip.Prefix{netip.MustParsePrefix("172.22.44.1/30")}, Inet6Address: []netip.Prefix{netip.MustParsePrefix("fd42:7072::1/126")}}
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
		if m.RawSrcAddr == nil || m.RawDstAddr == nil {
			return "", process.ErrInvalidNetwork
		}
		proto := int32(6)
		if m.NetWork == C.UDP {
			proto = 17
		}
		return f(m.RawSrcAddr.String(), m.RawDstAddr.String(), proto), nil
	}
}
