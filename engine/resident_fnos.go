//go:build linux && fnos

package engine

import (
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
)

const fnResumeFile = "fnos-resume.json"

type residentState struct {
	recovery bool
	Remember bool
	Running  bool
	Tun      bool
}

func (e *Engine) restorePriorProxy() {}
func (e *Engine) loadResident() {
	data, err := os.ReadFile(filepath.Join(e.home, fnResumeFile))
	var state residentState
	if err == nil && json.Unmarshal(data, &state) == nil {
		e.resident = state
	}
}
func (e *Engine) recoverNetwork() {
	if !e.resident.Remember || !e.resident.Running || e.warning != "" {
		return
	}
	if err := e.start(e.preferredPort, e.preferredLAN); err != nil {
		e.warning = "恢复代理失败：" + err.Error()
	} else if e.resident.Tun {
		if err := e.setTun(true); err != nil {
			e.warning = "已恢复代理端口，TUN 未恢复：" + err.Error()
		}
	}
}
func (e *Engine) configureStartup(enabled bool) error {
	next := residentState{Remember: enabled, Running: enabled && e.listener != nil, Tun: enabled && e.tunActive()}
	if err := e.storePreference(fnResumeFile, next); err != nil {
		return errors.New("无法保存代理恢复设置")
	}
	e.resident = next
	return nil
}
func (e *Engine) trackResident(path string, err error) error {
	if err == nil && e.resident.Remember {
		switch path {
		case "/flowlens/start", "/flowlens/stop", "/flowlens/entry", "/flowlens/tun":
			return e.configureStartup(true)
		}
	}
	return err
}
func (e *Engine) residentStatus(s map[string]any) {
	s["fnRemember"] = e.resident.Remember
	s["dataDirectory"] = e.home
	if err := checkTunAccess(); err != nil {
		s["tunUnavailable"] = err.Error()
	}
}
func (e *Engine) residentAPI(w http.ResponseWriter, r *http.Request) { http.NotFound(w, r) }
