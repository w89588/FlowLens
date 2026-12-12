package engine

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/netip"
	"os"
	"path/filepath"

	C "github.com/metacubex/mihomo/constant"
	LC "github.com/metacubex/mihomo/listener/config"
	"github.com/metacubex/mihomo/listener/sing_tun"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/mintfog/sniffy/internal/sysproxy"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

type platformState struct {
	system bool
	tun    *sing_tun.Listener
}
type previousProxy struct {
	Port    int
	Enabled *uint64
	Values  map[string]*string
}

const internetSettings = `Software\Microsoft\Windows\CurrentVersion\Internet Settings`

func (e *Engine) setSystem(on bool) error {
	file := filepath.Join(e.home, "previous-proxy.json")
	if on {
		if e.platform.system {
			return nil
		}
		if e.listener == nil {
			return errors.New("请先启动代理")
		}
		k, err := registry.OpenKey(registry.CURRENT_USER, internetSettings, registry.QUERY_VALUE)
		if err != nil {
			return err
		}
		defer k.Close()
		prev := previousProxy{Port: int(e.proxyPort.Load()), Values: map[string]*string{}}
		if v, _, err := k.GetIntegerValue("ProxyEnable"); err == nil {
			prev.Enabled = &v
		} else if !errors.Is(err, registry.ErrNotExist) {
			return err
		}
		for _, name := range []string{"ProxyServer", "ProxyOverride", "AutoConfigURL"} {
			v, _, err := k.GetStringValue(name)
			if err == nil {
				prev.Values[name] = &v
			} else if errors.Is(err, registry.ErrNotExist) {
				prev.Values[name] = nil
			} else {
				return err
			}
		}
		data, _ := json.Marshal(prev)
		if err = os.WriteFile(file, data, 0600); err != nil {
			return err
		}
		if err = sysproxy.Set("127.0.0.1", prev.Port); err != nil {
			_ = e.setSystem(false)
			return err
		}
		e.platform.system = true
		return nil
	}
	data, err := os.ReadFile(file)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil {
		return err
	}
	var prev previousProxy
	if err = json.Unmarshal(data, &prev); err != nil {
		return err
	}
	e.platform.system = false
	if !sysproxy.PointsTo("127.0.0.1", prev.Port) {
		return os.Remove(file)
	}
	if err = sysproxy.Clear(); err != nil {
		return err
	}
	k, err := registry.OpenKey(registry.CURRENT_USER, internetSettings, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	for name, v := range prev.Values {
		if name != "ProxyServer" && name != "ProxyOverride" && name != "AutoConfigURL" {
			continue
		}
		if v == nil {
			err = k.DeleteValue(name)
		} else {
			err = k.SetStringValue(name, *v)
		}
		if err != nil && !errors.Is(err, registry.ErrNotExist) {
			return err
		}
	}
	if prev.Enabled != nil {
		err = k.SetDWordValue("ProxyEnable", uint32(*prev.Enabled))
	} else {
		err = k.DeleteValue("ProxyEnable")
	}
	if err != nil && !errors.Is(err, registry.ErrNotExist) {
		return err
	}
	f := windows.NewLazySystemDLL("wininet.dll").NewProc("InternetSetOptionW")
	f.Call(0, 39, 0, 0)
	f.Call(0, 37, 0, 0)
	return os.Remove(file)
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
		e.platform.tun = nil
		return l.Close()
	}
	if e.listener == nil {
		return errors.New("请先启动代理")
	}
	if err := checkTunAccess(); err != nil {
		return err
	}
	opts := LC.Tun{Enable: true, Device: "Procs", Stack: C.TunMixed, MTU: 1500, AutoRoute: true, AutoDetectInterface: true,
		Inet4Address: []netip.Prefix{netip.MustParsePrefix("172.22.44.1/30")}, Inet6Address: []netip.Prefix{netip.MustParsePrefix("fd42:7072::1/126")},
		DNSHijack: []string{"any:53", "tcp://any:53"},
	}
	l, err := sing_tun.New(opts, tunnel.Tunnel)
	if err != nil {
		return fmt.Errorf("TUN 启动失败 %w", err)
	}
	e.platform.tun = l
	return nil
}
