package engine

import (
	"errors"
	"github.com/metacubex/mihomo/listener/sing_tun"
)

const mobileTunnel = true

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
