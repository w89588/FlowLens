package engine

import (
	"context"
	"errors"
	"fmt"
	"github.com/metacubex/mihomo/listener/sing_tun"
	tun "github.com/metacubex/sing-tun"
	"github.com/mintfog/sniffy/flowlens/internal/winservice"
	"golang.org/x/sys/windows"
	"net"
	"time"

	"github.com/metacubex/mihomo/tunnel"
)

const mobileTunnel = false

type platformState struct {
	storage *desktopStorage
	system  bool
	tun     *sing_tun.Listener
	proxy   proxyStore
	prompt  context.CancelFunc
	session net.Conn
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

func needsPortablePrompt() bool {
	return !windows.GetCurrentProcessToken().IsElevated() && winservice.Portable()
}

func (e *Engine) manualTun(ctx context.Context, on bool) error {
	if !on || e.tunActive() || !needsPortablePrompt() {
		return e.setEntryEnabled("tun", on)
	}
	return e.promptTun(ctx, winservice.Authorize)
}

// Called with mu held. Do not stall the proxy, local status requests or
// shutdown while the user is responding on the Windows secure desktop.
func (e *Engine) promptTun(ctx context.Context, authorize func(context.Context) (net.Conn, error)) error {
	wait, finish, err := e.beginTunPrompt(ctx)
	if err != nil {
		return err
	}
	e.mu.Unlock()
	conn, err := authorize(wait)
	e.mu.Lock()
	return finish(conn, err)
}

// Reserve the single prompt before releasing mu. The caller must also hold
// mu when finishing, including after cancellation or a failed authorization.
func (e *Engine) beginTunPrompt(ctx context.Context) (context.Context, func(net.Conn, error) error, error) {
	if e.platform.prompt != nil || e.managingService {
		return nil, nil, errors.New("正在等待管理员授权，请勿重复开启 TUN")
	}
	if e.listener == nil || e.resident.recovery {
		return nil, nil, errors.New("请先恢复系统代理并启动本地代理")
	}
	if e.tunPrefs.Strict {
		return nil, nil, errors.New("严格路由需要以管理员身份运行 FlowLens。使用临时授权前请先关闭严格路由。")
	}
	wait, cancel := context.WithTimeout(ctx, 100*time.Second)
	stop := func() bool { return false }
	if e.lifecycle != nil {
		stop = context.AfterFunc(e.lifecycle, cancel)
	}
	e.platform.prompt = cancel
	return wait, func(conn net.Conn, err error) error {
		defer cancel()
		defer stop()
		e.platform.prompt = nil
		if err != nil {
			return err
		}
		if wait.Err() != nil || e.lifecycle != nil && e.lifecycle.Err() != nil || e.listener == nil || e.tunActive() {
			conn.Close()
			return errors.New("已取消本次 TUN 请求")
		}
		e.platform.session = conn
		defer func() {
			if e.platform.session != nil {
				e.platform.session.Close()
				e.platform.session = nil
			}
		}()
		return e.setEntryEnabled("tun", true)
	}, nil
}

// Startup must publish its API without waiting for the secure desktop.
// Only the initial restore (possibly deferred until online) or a local
// retry can get here. Route notifications alone never re-arm the prompt.
func (e *Engine) resumePortableTun(authorize func(context.Context) (net.Conn, error), systemErr error) error {
	wait, finish, err := e.beginTunPrompt(context.Background())
	if err != nil {
		return err
	}
	r := &e.resident
	p, listener, system := r.prefs, e.listener, e.platform.system
	go func() {
		conn, err := authorize(wait)
		e.mu.Lock()
		defer e.mu.Unlock()
		if wait.Err() == context.Canceled || e.listener != listener || r.stopPending || r.recovery || r.displaced ||
			!r.prefs.Remember || !r.prefs.Running || r.prefs.Entry != p.Entry || r.prefs.Port != p.Port ||
			r.prefs.Fingerprint != p.Fingerprint || e.platform.system != system {
			e.platform.prompt()
			_ = finish(conn, err)
			return
		}
		if err == nil {
			err = e.verifyResumeOwnership(p)
			if err == nil {
				err = e.checkResumeLink(readLink(false))
			}
			if err != nil {
				conn.Close()
			}
		}
		if err = finish(conn, err); err != nil {
			r.recordError(errors.Join(systemErr, err))
			r.retry = !r.displaced
		}
	}()
	return nil
}

// Both privileged brokers return only a device. Routing policy, capture
// and traffic processing stay in the caller's unprivileged Mihomo stack.
func (e *Engine) setTun(on bool) error {
	if !on && e.platform.prompt != nil {
		e.platform.prompt()
	}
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
	if e.platform.session == nil {
		if err := checkTunAccess(); err != nil {
			return err
		}
	}
	opts := e.tunOptions()
	portable := e.platform.session != nil
	var broker *winservice.Device
	if !windows.GetCurrentProcessToken().IsElevated() {
		// The only TUN creation path in this host is serialized by Engine.mu.
		// Narrow the injected factory to this one listener construction.
		sing_tun.FlowLensDeviceFactory = func(options tun.Options) (tun.Tun, error) {
			var err error
			if portable {
				if e.platform.session == nil {
					return nil, errors.New("本次 TUN 授权已使用")
				}
				broker, err = winservice.OpenPortable(e.platform.session, options)
				e.platform.session = nil
			} else {
				broker, err = winservice.Connect(options)
			}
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
			if portable {
				e.resident.retry = false
				e.resident.message = "临时 TUN 进程已退出，已释放虚拟网卡。请手动重新开启 TUN。"
			}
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
