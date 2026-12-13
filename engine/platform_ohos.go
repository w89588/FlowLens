//go:build linux && ohos && !android

package engine

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/x509"
	"errors"

	"github.com/metacubex/mihomo/listener/sing_tun"
)

const mobileTunnel = true

// ConfigureHarmonyKeys is called in the app process before engine.New.
func ConfigureHarmonyKeys(material []byte) error {
	if len(material) != 32 {
		return errors.New("系统密钥服务未就绪")
	}
	block, err := aes.NewCipher(material)
	if err != nil {
		return err
	}
	keyMu.Lock()
	defer keyMu.Unlock()
	settingsKeyWrapper, err = cipher.NewGCMWithRandomNonce(block)
	return err
}

// Only the system VPN extension may provide a tunnel FD.
type platformState struct {
	system bool
	tun    *sing_tun.Listener
}

func startupEnabled() bool        { return false }
func setStartup(bool) error       { return errors.New("HarmonyOS 不支持自启动") }
func (e *Engine) tunActive() bool { return e.platform.tun != nil }
func checkTunAccess() error       { return errors.New("请通过鸿蒙系统授权 VPN") }
func (e *Engine) setTun(on bool) error {
	if on {
		return checkTunAccess()
	}
	if t := e.platform.tun; t != nil {
		e.platform.tun = nil
		return t.Close()
	}
	return nil
}
func (e *Engine) setSystem(on bool) error {
	if on {
		return errors.New("鸿蒙使用 VPN 接管流量")
	}
	return nil
}
func (e *Engine) entryHealth(s *entryReport) {
	s.Proxy = "应用手动代理"
	if e.tunActive() {
		s.Adapter = "HarmonyOS VPN 已连接"
		s.Proxy = "VPN"
		if routes, err := s.Settings.routes(); err == nil {
			s.Routes = routes[:min(64, len(routes))]
			s.RouteCount = len(routes)
		}
	}
}
func runningProcessNames() []string { return []string{} }
func checkRootTrust(_ *x509.Certificate, r *caReport) {
	r.Manual = false
	r.Detail = "请在手机上核对用户 CA 指纹"
}
func (e *Engine) installCA(string) error { return errors.New("请在测试应用中配置证书") }
func (e *Engine) VPNActive() bool        { e.mu.Lock(); defer e.mu.Unlock(); return e.tunActive() }
