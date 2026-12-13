//go:build linux && ohos && !android

package engine

import (
	"context"
	"crypto/x509"
	"errors"
)

// A foreground HarmonyOS application must never try to claim a Linux TUN
// device. Only the local mixed listener is offered by the ArkUI host.
type platformState struct{ system bool }

func startupEnabled() bool        { return false }
func setStartup(bool) error       { return errors.New("HarmonyOS 不支持自启动") }
func (e *Engine) tunActive() bool { return false }
func checkTunAccess() error       { return errors.New("HarmonyOS 版仅支持手动代理") }
func (e *Engine) setTun(on bool) error {
	if on {
		return checkTunAccess()
	}
	return nil
}
func (e *Engine) setSystem(on bool) error    { return e.setTun(on) }
func (e *Engine) entryHealth(s *entryReport) { s.Proxy = "应用手动代理" }
func runningProcessNames() []string          { return []string{} }
func checkRootTrust(_ *x509.Certificate, r *caReport) {
	r.Manual = true
	r.Detail = "请在测试应用中核对证书信任"
}
func (e *Engine) installCA(string) error    { return errors.New("请在测试应用中配置证书") }
func (e *Engine) watchLink(context.Context) {}
func (e *Engine) sceneLinkCurrent() bool    { return false }
func (e *Engine) sceneProxySafe() bool      { return false }
