package engine

import (
	"errors"
	"fmt"
	"github.com/metacubex/mihomo/listener/sing_tun"
	tun "github.com/metacubex/sing-tun"
	"github.com/mintfog/sniffy/flowlens/internal/winservice"
	"golang.org/x/sys/windows"

	"github.com/metacubex/mihomo/tunnel"
)

const mobileTunnel = false

type platformState struct {
	system bool
	tun    *sing_tun.Listener
	proxy  proxyStore
}

func (e *Engine) tunActive() bool { return e.platform.tun != nil }

// Changing an adapter's address families requires a new listener. Keep the
// current connections alive through profile edits, trials and rollbacks.
func (e *Engine) tunRouteNotice() string {
	if !e.tunActive() || e.liveConfig == nil {
		return ""
	}
	active := len(e.platform.tun.Config().Inet6Address) > 0
	if active == e.tunIPv6Enabled() {
		return ""
	}
	if active {
		return "TUN 仍在接管 IPv6。请在方便中断连接时重新开启 TUN，切换为仅 IPv4。"
	}
	return "TUN 目前仅接管 IPv4。请在方便中断连接时重新开启 TUN，启用 IPv6。"
}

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
		sing_tun.FlowLensDeviceFactory = func(options tun.Options) (tun.Tun, error) {
			var err error
			broker, err = winservice.Connect(options)
			if err != nil {
				return nil, err
			}
			return broker, nil
		}
		defer func() { sing_tun.FlowLensDeviceFactory = nil }()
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
			e.tunDisconnected()
		}()
	}
	return nil
}

func (e *Engine) tunDisconnected() {
	r := &e.resident
	r.message = "TUN 服务已断开，已释放虚拟网卡。"
	if e.platform.system {
		r.message += "系统代理仍在运行。"
	}
	want, _ := parseEntry(r.prefs.Entry)
	r.retry = r.prefs.Remember && r.prefs.Running && want.tun && want.system == e.platform.system && !r.stopPending && !r.recovery
	if !r.retry {
		r.message += "请检查服务并重新开启 TUN。"
	}
}
