package engine

import (
	"errors"
	"fmt"
	"github.com/metacubex/mihomo/listener/sing_tun"
	tun "github.com/metacubex/sing-tun"
	"github.com/mintfog/sniffy/procs/internal/winservice"
	"golang.org/x/sys/windows"

	"github.com/metacubex/mihomo/tunnel"
)

type platformState struct {
	system bool
	tun    *sing_tun.Listener
	proxy  proxyStore
}

func (e *Engine) tunActive() bool { return e.platform.tun != nil }

// Use the same Mihomo stack for UDP and TCP. Never elevate a background helper
// from a user-writable directory or silently fall back to bypassing UDP rules.
func (e *Engine) setTun(on bool) error {
	if e.tunActive() == on {
		return nil
	}
	if !on {
		l := e.platform.tun
		if err := l.Close(); err != nil {
			return fmt.Errorf("TUN 关闭失败 %w", err)
		}
		e.platform.tun = nil
		return nil
	}
	if e.listener == nil {
		return errors.New("请先启动代理")
	}
	if err := checkTunAccess(); err != nil {
		return err
	}
	opts := e.tunOptions()
	var broker *winservice.Device
	if !windows.GetCurrentProcessToken().IsElevated() {
		// The only TUN creation path in this host is serialized by Engine.mu.
		// Narrow the injected factory to this one listener construction.
		sing_tun.ProcsDeviceFactory = func(options tun.Options) (tun.Tun, error) {
			var err error
			broker, err = winservice.Connect(options)
			if err != nil {
				return nil, err
			}
			return broker, nil
		}
		defer func() { sing_tun.ProcsDeviceFactory = nil }()
	}
	l, err := sing_tun.New(opts, tunnel.Tunnel)
	if err != nil {
		if broker != nil {
			_ = broker.Close()
		}
		return fmt.Errorf("TUN 启动失败 %w", err)
	}
	e.platform.tun = l
	if broker != nil {
		go func() {
			<-broker.Done()
			e.mu.Lock()
			defer e.mu.Unlock()
			if e.platform.tun != l {
				return
			}
			_ = l.Close()
			e.platform.tun = nil
			e.resident.message = "TUN 服务连接已断开，已释放虚拟网卡。请检查服务并重新选择入口。"
			e.resident.retry = e.resident.prefs.Remember && e.resident.prefs.Entry == "tun"
		}()
	}
	return nil
}
