package engine

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/metacubex/mihomo/component/iface"
	"github.com/metacubex/mihomo/component/resolver"
)

const residentFile = "resident.json"

type residentPrefs struct {
	Hide        bool   `json:"hide"`
	Remember    bool   `json:"remember"`
	Running     bool   `json:"running"`
	Entry       string `json:"entry"`
	Fingerprint string `json:"fingerprint,omitempty"`
}

type residentState struct {
	prefs                                                 residentPrefs
	recovery, displaced, stopPending, retry, portConflict bool
	message, recoveryError, systemFingerprint             string
	lastWake                                              time.Time
}

func (e *Engine) loadResident() {
	b, err := os.ReadFile(filepath.Join(e.home, residentFile))
	if errors.Is(err, os.ErrNotExist) {
		return
	}
	var p residentPrefs
	if err != nil || json.Unmarshal(b, &p) != nil || (p.Entry != "" && p.Entry != "system" && p.Entry != "tun" && p.Entry != "manual") {
		e.resident.message = "常驻设置读取失败，已禁用自动接管。请在设置中重新保存。"
		return
	}
	e.resident.prefs = p
}

func (e *Engine) storeResident(p residentPrefs) error {
	if err := e.storePreference(residentFile, p); err != nil {
		e.resident.message = "未能保存常驻设置，请检查数据目录权限。"
		return errors.New(e.resident.message)
	}
	e.resident.prefs = p
	return nil
}

func (e *Engine) networkPrefs(p residentPrefs) residentPrefs {
	p.Entry, p.Fingerprint = "manual", ""
	p.Running = p.Remember && e.listener != nil
	if p.Running {
		if e.platform.system {
			p.Entry = "system"
			p.Fingerprint = e.resident.systemFingerprint
		} else if e.tunActive() {
			p.Entry = "tun"
		}
	}
	return p
}

func (e *Engine) trackResident(path string, err error) error {
	r := &e.resident
	switch path {
	case "/procs/entry", "/procs/system", "/procs/tun", "/procs/start", "/procs/port", "/procs/stop":
	default:
		return err
	}
	if err != nil {
		if path == "/procs/stop" {
			r.stopPending = true
		}
		if path == "/procs/start" {
			r.recordError(err)
		}
		return err
	}
	r.message = ""
	r.portConflict = false
	r.retry = false
	r.stopPending = false
	if r.prefs.Remember && path != "/procs/port" {
		return e.storeResident(e.networkPrefs(r.prefs))
	}
	return nil
}

func (r *residentState) recordError(err error) {
	r.message = err.Error()
	r.portConflict = strings.Contains(r.message, "无法监听")
}

func (e *Engine) recoverNetwork() {
	// Clean up any unfinished previous transaction before considering startup.
	// Restoring an interrupted proxy is independent of the opt-in to auto-start.
	if err := e.setSystem(false); err != nil {
		if prev, journalErr := e.readJournal(); journalErr == nil && e.warning == "" {
			cur, readErr := e.proxyStore().read()
			if readErr == nil && matchesProxyField(cur, proxyClaim(prev.Port), "ProxyServer") && cur.Enabled != nil && *cur.Enabled == 1 {
				if startErr := e.start(prev.Port, false); startErr == nil {
					e.platform.system = true
				} else {
					e.resident.recordError(startErr)
				}
			}
		}
		return
	}
	r := &e.resident
	if !r.prefs.Remember || !r.prefs.Running || e.warning != "" {
		return
	}
	if err := e.resumeRemembered(); err != nil {
		r.recordError(err)
		r.retry = !r.displaced
	}
}

func (e *Engine) resumeRemembered() error {
	p := e.resident.prefs
	if !p.Remember || !p.Running {
		return nil
	}
	if e.listener == nil {
		if err := e.start(e.preferredPort, false); err != nil {
			return err
		}
	}
	if p.Entry == "" || p.Entry == "manual" {
		return nil
	}
	if p.Entry == "system" {
		if err := e.verifySystemResume(p); err != nil {
			return err
		}
	}
	return e.switchEntry(p.Entry)
}

func (e *Engine) verifySystemResume(p residentPrefs) error {
	fingerprint, err := e.proxyFingerprint()
	if err != nil {
		return errors.New("无法核对系统代理，已保留手动入口，请稍后重试")
	}
	if !e.resident.displaced && fingerprint == p.Fingerprint {
		return nil
	}
	e.resident.displaced = true
	if err := e.storeResident(e.networkPrefs(p)); err != nil {
		return err
	}
	return errors.New("Windows 代理设置已变化，未自动接管。请在主窗口重新选择入口。")
}

func (e *Engine) reconcileSystem() {
	r := &e.resident
	if !e.platform.system || r.recovery {
		return
	}
	owned, err := e.checkSystemOwnership()
	if err != nil {
		r.message = "无法读取 Windows 系统代理，请检查当前用户权限。"
		return
	}
	if owned {
		return
	}
	// Stop owning a changed endpoint immediately and preserve the user's change.
	r.displaced = true
	if err := e.setSystem(false); err != nil {
		return
	}
	r.message = "检测到其他程序更改了系统代理，已保留其设置并切回手动入口。"
	if r.prefs.Remember {
		_ = e.storeResident(e.networkPrefs(r.prefs))
	}
}

func (e *Engine) residentStatus(status map[string]any) {
	e.reconcileSystem()
	r := &e.resident
	status["system"] = e.platform.system
	status["resident"] = map[string]any{
		"hide": r.prefs.Hide, "remember": r.prefs.Remember, "running": r.prefs.Running,
		"entry": r.prefs.Entry, "message": r.message, "recovery": r.recoveryError,
		"retry": r.retry || r.stopPending, "portConflict": r.portConflict,
	}
}

func (e *Engine) resumeNetwork() error {
	r := &e.resident
	if time.Since(r.lastWake) < 3*time.Second {
		return nil
	}
	r.lastWake = time.Now()
	iface.FlushCache()
	resolver.ClearCache()
	resolver.ResetConnection()
	e.reconcileSystem()
	if r.recovery || r.stopPending {
		return nil
	}
	// sing-tun monitors adapter changes and updates its auto-route; do not cycle a
	// healthy TUN interface or forcibly take over a new third-party proxy here.
	if r.retry && !r.portConflict && !r.displaced {
		return e.retryResident()
	}
	return nil
}

func (e *Engine) retryResident() error {
	r := &e.resident
	if r.stopPending {
		return e.trackResident("/procs/stop", e.stopNetwork())
	}
	if r.recovery {
		if err := e.setSystem(false); err != nil {
			return err
		}
		return e.trackResident("/procs/entry", nil)
	}
	if r.retry {
		if err := e.resumeRemembered(); err != nil {
			r.recordError(err)
			r.retry = !r.displaced
			return err
		}
	}
	r.retry, r.portConflict = false, false
	r.message = ""
	return nil
}

func (e *Engine) freePort() error {
	if e.listener != nil || e.resident.recovery {
		return errors.New("已有网络入口或尚未完成代理恢复")
	}
	if err := e.start(0, false); err != nil {
		return err
	}
	port := int(e.proxyPort.Load())
	if err := e.storePreference("port.json", port); err != nil {
		return errors.Join(fmt.Errorf("无法保存端口 %d", port), e.stopNetwork())
	}
	e.preferredPort = port
	return e.trackResident("/procs/start", nil)
}

func (e *Engine) residentAPI(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "POST required", 405)
		return
	}
	var req struct {
		Action         string
		Hide, Remember *bool
		Confirm        bool
	}
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096))
	dec.DisallowUnknownFields()
	if dec.Decode(&req) != nil || dec.Decode(&struct{}{}) != io.EOF {
		send(w, nil, errors.New("常驻选项无效"))
		return
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	var err error
	switch req.Action {
	case "settings":
		p := e.resident.prefs
		if req.Hide != nil {
			p.Hide = *req.Hide
		}
		if req.Remember != nil {
			if *req.Remember && !p.Remember && !req.Confirm {
				send(w, nil, errors.New("请确认是否允许下次启动时恢复网络入口"))
				return
			}
			p.Remember = *req.Remember
			p = e.networkPrefs(p)
		}
		err = e.storeResident(p)
		if err == nil && !p.Remember {
			e.resident.retry = false
		}
	case "retry":
		err = e.retryResident()
	case "wake":
		err = e.resumeNetwork()
	case "freePort":
		if !req.Confirm {
			err = errors.New("请先确认更换监听端口")
		} else {
			err = e.freePort()
		}
	case "quit":
		// Deliberately skip trackResident: a normal exit must not forget the last
		// user-selected state, while an explicit Stop must.
		err = e.stopNetwork()
	case "dismiss":
		if !e.resident.recovery {
			e.resident.message = ""
			e.resident.retry = false
			e.resident.portConflict = false
		}
	default:
		err = errors.New("不支持的常驻操作")
	}
	send(w, nil, err)
}
