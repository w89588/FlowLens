package engine

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/mintfog/sniffy/flowlens/internal/winservice"
)

const residentFile = "resident.json"

type residentPrefs struct {
	Hide             bool   `json:"hide"`
	Remember         bool   `json:"remember"`
	RememberDisabled bool   `json:"rememberDisabled,omitempty"`
	Running          bool   `json:"running"`
	Entry            string `json:"entry"`
	Port             int    `json:"port,omitempty"`
	Fingerprint      string `json:"fingerprint,omitempty"`
}

type residentState struct {
	prefs                                                 residentPrefs
	quarantined                                           bool
	recovery, displaced, stopPending, retry, portConflict bool
	message, recoveryError, systemFingerprint             string
}

func (e *Engine) loadResident() {
	b, err := os.ReadFile(filepath.Join(e.home, residentFile))
	if errors.Is(err, os.ErrNotExist) {
		return
	}
	var p residentPrefs
	if err != nil || json.Unmarshal(b, &p) != nil || (p.Remember && p.RememberDisabled) || p.Port < 0 || p.Port > 65535 ||
		(p.Entry != "" && p.Entry != "manual" && !p.takesOver()) {
		e.resident.message = "常驻设置读取失败，已禁用自动接管。请在设置中重新保存。"
		return
	}
	e.resident.prefs = p
}

func (p residentPrefs) takesOver() bool {
	s, _ := parseEntry(p.Entry)
	return s.system || s.tun
}

func (e *Engine) storeResident(p residentPrefs) error {
	if err := e.storePreference(residentFile, p); err != nil {
		e.resident.message = "未能保存常驻设置，请检查数据目录权限。"
		return errors.New(e.resident.message)
	}
	e.resident.prefs = p
	return nil
}

func (p residentPrefs) stopped() residentPrefs {
	p.Running, p.Entry, p.Fingerprint, p.Port = false, "manual", "", 0
	return p
}

func (e *Engine) networkPrefs(p residentPrefs) residentPrefs {
	p = p.stopped()
	p.Running = p.Remember && e.listener != nil && !e.resident.stopPending && !e.resident.recovery
	if p.Running {
		// An explicit or automatically assigned port can differ from port.json.
		p.Port = int(e.proxyPort.Load())
		p.Entry = e.activeEntry().mode()
		if e.platform.system {
			// In both modes that own the proxy, compare against the settings
			// from before takeover, never our own loopback endpoint.
			p.Fingerprint = e.resident.systemFingerprint
		} else if e.tunActive() && !e.resident.displaced {
			// Never adopt another program's new proxy as a trusted startup
			// baseline while keeping an already running tunnel alive.
			p.Fingerprint, _ = e.proxyFingerprint()
		}
	}
	return p
}

func (e *Engine) trackResident(path string, err error) error {
	r := &e.resident
	switch path {
	case "/flowlens/entry", "/flowlens/system", "/flowlens/tun", "/flowlens/start", "/flowlens/port", "/flowlens/stop":
	default:
		return err
	}
	e.health.link.timer.cancel()
	if err != nil {
		if path == "/flowlens/stop" {
			r.stopPending = true
			r.recordError(err)
			// Preserve the user's intent even when cleanup still needs a live
			// loopback listener to recover the Windows proxy.
			if r.prefs.Remember && r.prefs.Running {
				if saveErr := e.storeResident(r.prefs.stopped()); saveErr != nil {
					return errors.Join(err, saveErr)
				}
			}
		}
		if path == "/flowlens/start" {
			r.recordError(err)
		}
		return err
	}
	r.message = ""
	r.portConflict = false
	r.retry = false
	r.stopPending = false
	if (path == "/flowlens/tun" || path == "/flowlens/entry") && e.tunActive() && !e.platform.system {
		r.displaced = false // the user explicitly chose the tunnel again
	}
	if r.prefs.Remember {
		if path == "/flowlens/port" {
			// A port change while an earlier restore is blocked supersedes
			// the saved listener without starting it.
			if r.prefs.Running {
				p := r.prefs
				p.Port = e.preferredPort
				return e.storeResident(p)
			}
			return nil
		}
		if path == "/flowlens/stop" {
			return e.storeResident(r.prefs.stopped())
		}
		return e.storeResident(e.networkPrefs(r.prefs))
	}
	return nil
}

func (r *residentState) recordError(err error) {
	r.message = err.Error()
	r.portConflict = strings.Contains(r.message, "无法监听")
}

// This must run before profile decryption, geodata and the API listener. A
// failed engine startup must not strand Windows on a dead loopback port.
func (e *Engine) restorePriorProxy() {
	_ = e.setSystem(false) // setSystem keeps the record and the retry reason on failure.
	if e.resident.quarantined {
		// The rest of startup can still fail, e.g. on a damaged profile.
		// Do not let the next launch apply stale remembered ownership.
		e.loadResident()
		e.forgetInterruptedEntry()
	}
}

func (e *Engine) forgetInterruptedEntry() {
	if p := e.resident.prefs; p.Running {
		_ = e.storeResident(p.stopped())
	}
}

func (e *Engine) recoverNetwork() {
	e.mu.Lock()
	defer e.mu.Unlock()
	// A damaged journal never constitutes consent to resume a remembered entry.
	if e.resident.quarantined {
		e.forgetInterruptedEntry()
		return
	}
	if e.resident.recovery {
		if prev, journalErr := e.readJournal(); journalErr == nil && e.warning == "" {
			cur, readErr := e.proxyStore().read()
			if readErr == nil && matchesProxyField(cur, proxyClaim(prev.Port), "ProxyServer") && cur.Enabled != nil && *cur.Enabled == 1 {
				// Only keep the stranded local proxy alive during cleanup.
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
	if r.prefs.takesOver() {
		now := time.Now()
		observed := readLink(false)
		e.observeLink(now, observed, false)
		if err := e.checkResumeLink(observed); err != nil {
			r.recordError(err)
			if errors.Is(err, errLinkUnavailable) && e.canAutoResume() {
				e.health.link.timer.arm(now)
				r.retry = true
				r.message = "等待默认网络恢复，最多自动重试 4 次。"
			}
			return
		}
	}
	if err := e.resumeRemembered(); err != nil {
		r.recordError(err)
		r.retry = !r.displaced
	}
}

func (e *Engine) rememberedEndpoint() (int, bool) {
	port := e.resident.prefs.Port
	if port == 0 {
		port = e.preferredPort // resident.json written before port tracking
	}
	// A one-off /start request cannot grant permanent LAN access.
	return port, e.preferredLAN
}

func (e *Engine) resumeRemembered() error {
	if needsPortablePrompt() {
		return e.resumeWithAuthorization(winservice.Authorize)
	}
	return e.resumeWithAuthorization(nil)
}

func (e *Engine) resumeWithAuthorization(authorize func(context.Context) (net.Conn, error)) error {
	p := e.resident.prefs
	if !p.Remember || !p.Running {
		return nil
	}
	want, _ := parseEntry(p.Entry)
	active := e.activeEntry()
	if p.takesOver() {
		if active.system || active.tun {
			// Only resume a missing half of the remembered pair. Refuse
			// stale retries on another port or after a manual mode change.
			if p.Entry != "both" || active == want || e.resident.recovery || e.resident.displaced ||
				p.Port != int(e.proxyPort.Load()) || e.listener == nil {
				return errors.New("网络入口已变化，请手动选择入口")
			}
		}
		if err := e.verifyResumeOwnership(p); err != nil {
			return err
		}
	}
	if e.listener == nil {
		if err := e.start(e.rememberedEndpoint()); err != nil {
			return err
		}
	}
	var systemErr, tunErr error
	if want.system && !active.system {
		systemErr = e.setEntryEnabled("system", true)
	}
	if want.tun && !active.tun {
		// A failed registry write may have been rolled back. Recheck before
		// restoring TUN independently, never during an incomplete recovery.
		if systemErr != nil {
			if e.resident.recovery || e.resident.displaced {
				return systemErr
			}
			if err := e.verifySystemResume(p); err != nil {
				return errors.Join(systemErr, err)
			}
		}
		if authorize != nil {
			tunErr = e.resumePortableTun(authorize, systemErr)
		} else {
			tunErr = e.setEntryEnabled("tun", true)
		}
	}
	if tunErr != nil && e.platform.system {
		return fmt.Errorf("系统代理仍在运行，TUN 恢复失败。%w", tunErr)
	}
	if systemErr != nil && e.tunActive() {
		return fmt.Errorf("TUN 仍在运行，系统代理恢复失败。%w", systemErr)
	}
	return errors.Join(systemErr, tunErr)
}

func (e *Engine) verifyResumeOwnership(p residentPrefs) error {
	if !e.platform.system {
		return e.verifySystemResume(p)
	}
	owned, err := e.checkSystemOwnership()
	if err != nil || !owned || p.Fingerprint == "" || p.Fingerprint != e.resident.systemFingerprint {
		return errors.New("无法确认 Windows 系统代理仍由 FlowLens 管理，已暂停恢复 TUN")
	}
	return nil
}

func (e *Engine) verifySystemResume(p residentPrefs) error {
	fingerprint, err := e.proxyFingerprint()
	if err != nil {
		return errors.New("无法核对系统代理，未自动接管，请稍后重试")
	}
	if !e.resident.displaced && fingerprint == p.Fingerprint && p.Fingerprint != "" {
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
	r.retry = false
	r.message = "其他程序已更改系统代理，已保留其设置。"
	if e.tunActive() {
		r.message += "TUN 仍在运行。"
	} else {
		r.message += "已切回手动代理。"
	}
	if r.prefs.Remember {
		_ = e.storeResident(e.networkPrefs(r.prefs))
	}
}

func (e *Engine) residentStatus(status map[string]any) {
	e.desktopStatus(status)
	e.reconcileSystem()
	r := &e.resident
	if e.warning == "" {
		status["warning"] = e.tunRouteNotice()
	}
	status["system"] = e.platform.system
	status["resident"] = map[string]any{
		"hide": r.prefs.Hide, "remember": r.prefs.Remember, "running": r.prefs.Running,
		"entry": r.prefs.Entry, "message": r.message, "recovery": r.recoveryError,
		"retry": r.retry || r.stopPending, "portConflict": r.portConflict,
	}
}

func (e *Engine) resumeNetwork() error {
	e.pollNetwork(time.Now(), true)
	return nil
}

func (e *Engine) retryResident() error {
	e.health.link.timer.cancel()
	r := &e.resident
	if r.stopPending {
		return e.trackResident("/flowlens/stop", e.stopNetwork())
	}
	if r.recovery {
		if err := e.setSystem(false); err != nil {
			return err
		}
		return e.trackResident("/flowlens/entry", nil)
	}
	if r.retry {
		if r.prefs.takesOver() {
			if err := e.checkResumeLink(readLink(e.tunActive())); err != nil {
				r.recordError(err)
				return err
			}
		}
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
	if err := e.start(0, e.preferredLAN); err != nil {
		return err
	}
	port := int(e.proxyPort.Load())
	if err := e.storePreference("port.json", port); err != nil {
		return errors.Join(fmt.Errorf("无法保存端口 %d", port), e.stopNetwork())
	}
	e.preferredPort = port
	return e.trackResident("/flowlens/start", nil)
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
			p.RememberDisabled = !p.Remember
			p = e.networkPrefs(p)
		}
		err = e.storeResident(p)
		if err == nil && req.Remember != nil {
			e.health.link.timer.cancel()
			if !p.Remember && e.resident.retry {
				e.resident.message = ""
			}
			e.resident.retry = false
		}
	case "cancelStartup":
		if e.health.link.timer.armed() {
			e.health.link.timer.cancel()
			e.resident.retry = false
			e.resident.message = ""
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
		e.health.link.timer.cancel()
		// Deliberately skip trackResident: a normal exit must not forget the last
		// user-selected state, while an explicit Stop must.
		err = e.stopNetwork()
	case "dismiss":
		e.health.link.timer.cancel()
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
