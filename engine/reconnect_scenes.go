package engine

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"time"
)

const sceneFile = "network-scenes.bin"
const sceneDelay = 3 * time.Second
const sceneLimit = 32

type sceneBinding struct {
	ID      string `json:"id"`
	Kind    string `json:"kind"`
	Profile string `json:"profile"`
	Digest  string `json:"digest"`
	Manual  bool   `json:"manual"`
}
type sceneSettings struct {
	Enabled bool           `json:"enabled"`
	Key     string         `json:"key"`
	Items   []sceneBinding `json:"items"`
}
type sceneState struct {
	transient        [32]byte
	prefs            sceneSettings
	loaded, damaged  bool
	version, network string
	current, last    [32]byte
	manual           bool
	kind, message    string
	settled          time.Time
	pending          *sceneTicket
}
type sceneTicket struct {
	nonce, revision, active, target string
	approved                        bool
}
type sceneRequest struct {
	Action, Version, Network, Revision, ID, Ticket string
	Confirm, Ready                                 bool
}

var staleScene = errors.New("网络或配置已变更，请刷新后再操作")

func sceneToken(s string, n int) bool {
	_, err := hex.DecodeString(s)
	return len(s) == n && err == nil
}
func validSceneSettings(p sceneSettings) bool {
	if !sceneToken(p.Key, 64) || len(p.Items) > sceneLimit || p.Enabled && len(p.Items) == 0 {
		return false
	}
	seen := map[string]bool{}
	for _, v := range p.Items {
		if !sceneToken(v.Digest, 64) || !sceneToken(v.ID, 24) || seen[v.Digest] || seen[v.ID] || v.Profile == "" || len(v.Profile) > 256 || v.Kind == "" || len(v.Kind) > 32 {
			return false
		}
		seen[v.Digest], seen[v.ID] = true, true
	}
	return true
}

func (e *Engine) loadScenes() {
	s := &e.health.scenes
	*s = sceneState{loaded: true, version: token()[:24], prefs: sceneSettings{Key: token()}}
	f, err := os.Open(filepath.Join(e.home, sceneFile))
	if errors.Is(err, os.ErrNotExist) {
		return
	}
	if err == nil {
		defer f.Close()
		b, err := io.ReadAll(io.LimitReader(f, 128<<10))
		if err == nil && bytes.HasPrefix(b, []byte(localHeader)) {
			var prefs sceneSettings
			plain, err := e.openSettings(b)
			if err == nil && json.Unmarshal(plain, &prefs) == nil && validSceneSettings(prefs) {
				s.prefs = prefs
				return
			}
		}
	}
	s.damaged = true
	s.message = "无法读取本机网络关联，已暂停。重置前将保留原文件。"
}
func (p sceneSettings) digest(key [32]byte) string {
	if key == [32]byte{} {
		return ""
	}
	mac := hmac.New(sha256.New, []byte(p.Key))
	mac.Write(key[:])
	return hex.EncodeToString(mac.Sum(nil))
}
func (p sceneSettings) match(key [32]byte) *sceneBinding {
	d := p.digest(key)
	for i := range p.Items {
		if p.Items[i].Digest == d {
			return &p.Items[i]
		}
	}
	return nil
}
func (s *sceneState) arm(now time.Time, l profileLibrary, explicit bool) {
	s.pending = nil
	if !s.prefs.Enabled || s.damaged || s.current == [32]byte{} {
		return
	}
	b := s.prefs.match(s.current)
	if b == nil {
		return
	}
	if l.find(b.Profile) == nil {
		s.message = "关联配置已删除，请重新关联。"
		return
	}
	if l.Active == b.Profile {
		s.message = "当前已使用关联配置。"
		return
	}
	if (s.manual || b.Manual) && !explicit {
		s.message = "此网络缺少独有标识，请核对后确认本次切换。"
		return
	}
	s.settled = now.Add(sceneDelay)
	s.pending = &sceneTicket{nonce: token(), revision: l.Revision, active: l.Active, target: b.Profile, approved: explicit}
	s.message = "已匹配网络。返回主界面、保存或放弃草稿后自动切换。"
}

// A short loss of connectivity is not a new visit. Never undo a manual
// profile choice on DHCP renewals, resumes or repeated notifications.
func (s *sceneState) observe(now time.Time, v linkObservation, l profileLibrary) {
	if !s.loaded || s.damaged {
		return
	}
	if !v.known || !v.online || v.external || v.scene == [32]byte{} {
		if v.known && v.online && !v.external && v.kind != "" && v.kind != s.kind {
			s.last = [32]byte{}
		}
		s.current = [32]byte{}
		s.network = ""
		s.pending = nil
		s.message = ""
		return
	}
	if s.current == v.scene && s.manual == v.manual && (!s.manual || s.transient == v.identity) {
		return
	}
	s.current, s.manual, s.kind = v.scene, v.manual, v.kind
	s.transient = v.identity
	s.network = token()[:24]
	s.settled = now.Add(sceneDelay)
	s.pending = nil
	s.message = ""
	if s.last == s.current {
		if s.prefs.Enabled && s.prefs.match(s.current) != nil {
			s.message = "仍是上次网络，保留当前配置。"
		}
		return
	}
	s.last = s.current
	s.arm(now, l, false)
}

// Called by the local status poll under Engine.mu. No filesystem, network,
// proxy read or profile parse takes place here. A UI with unsaved edits
// withholds acknowledgement. Paired and capture windows cannot authorize it.
func (e *Engine) sceneStatus(status map[string]any) {
	if ticket := e.pendingScene(time.Now()); ticket != nil {
		status["sceneTicket"] = ticket.nonce
	}
}
func (e *Engine) pendingScene(now time.Time) *sceneTicket {
	s := &e.health.scenes
	t := s.pending
	if t == nil || s.damaged || !s.prefs.Enabled || s.network == "" {
		return nil
	}
	if e.library.Active != t.active || e.library.Revision != t.revision {
		s.pending = nil
		s.message = "配置已手动切换或更新，保留当前选择。"
		return nil
	}
	if now.Before(s.settled) || e.health.link.timer.armed() || e.resident.recovery || e.warning != "" || e.lifecycle != nil && e.lifecycle.Err() != nil {
		return nil
	}
	return t
}

func (e *Engine) sceneView() map[string]any {
	s := &e.health.scenes
	entries := []any{}
	for _, p := range e.library.Entries {
		entries = append(entries, map[string]string{"id": p.ID, "name": p.Name})
	}
	current := ""
	if b := s.prefs.match(s.current); b != nil {
		current = b.ID
	}
	items := []any{}
	for _, b := range s.prefs.Items {
		x := e.library.find(b.Profile)
		name := "原配置已删除"
		if x != nil {
			name = x.Name
		}
		items = append(items, map[string]any{"id": b.ID, "name": name, "profile": b.Profile, "kind": b.Kind, "manual": b.Manual, "missing": x == nil})
	}
	return map[string]any{
		"supported": runtime.GOOS != "linux" || mobileTunnel,
		"enabled":   s.prefs.Enabled, "version": s.version, "network": s.network, "kind": s.kind,
		"revision": e.library.Revision, "active": e.library.Active, "profiles": entries,
		"items": items, "current": current, "damaged": s.damaged, "manual": s.manual,
		"pending": s.pending != nil, "message": s.message,
	}
}

func (e *Engine) editScene(q sceneRequest, now time.Time, current func() bool) error {
	s := &e.health.scenes
	if !q.Confirm || q.Version != s.version || !s.loaded || q.Revision != e.library.Revision {
		return staleScene
	}
	if s.damaged && q.Action != "reset" {
		return errors.New("关联设置无法读取，请先重置")
	}
	p := s.prefs
	p.Items = slices.Clone(p.Items)
	recheck := false
	switch q.Action {
	case "bind", "use":
		if s.network == "" || q.Network != s.network || s.current == [32]byte{} || !current() {
			return staleScene
		}
		b := p.match(s.current)
		if q.Action == "use" {
			if !p.Enabled || b == nil || b.ID != q.ID || e.library.find(b.Profile) == nil {
				return staleScene
			}
			s.arm(now, e.library, true)
			return nil
		}
		if e.library.find(q.ID) == nil {
			return staleScene
		}
		// On a fresh installation the single default profile has a volatile
		// ID until its first save. Persist it through the existing library API
		// before recording a binding that refers to that ID.
		if len(e.library.Entries) == 1 {
			if _, err := os.Stat(filepath.Join(e.home, "routing.json")); errors.Is(err, os.ErrNotExist) {
				if err = e.saveLibrary(e.profile, e.library); err != nil {
					return errors.New("无法保存默认配置，未关联网络")
				}
			} else if err != nil {
				return errors.New("无法确认配置库状态，未关联网络")
			}
		}
		if b == nil {
			if len(p.Items) >= sceneLimit {
				return errors.New("最多保留 32 项网络关联，请先移除不用的关联")
			}
			p.Items = append(p.Items, sceneBinding{ID: token()[:24], Digest: p.digest(s.current)})
			b = &p.Items[len(p.Items)-1]
		}
		b.Profile, b.Kind, b.Manual = q.ID, s.kind, s.manual
		recheck = true
	case "remove":
		i := slices.IndexFunc(p.Items, func(b sceneBinding) bool { return b.ID == q.ID })
		if i < 0 {
			return staleScene
		}
		p.Items = slices.Delete(p.Items, i, i+1)
		if len(p.Items) == 0 {
			p.Enabled = false
		}
	case "enable":
		if len(p.Items) == 0 {
			return errors.New("请先关联一个网络")
		}
		if q.Network != s.network {
			return staleScene
		}
		p.Enabled = true
		recheck = true
	case "pause":
		p.Enabled = false
	case "reset":
		p = sceneSettings{Key: token()}
	default:
		return errors.New("不支持的场景操作")
	}
	data, err := json.Marshal(p)
	if err != nil || !validSceneSettings(p) || e.writeRouting(sceneFile, data) != nil {
		return errors.New("无法保存本机网络关联，原设置未改动")
	}
	s.prefs = p
	s.version = token()[:24]
	s.damaged = false
	s.message = ""
	s.pending = nil
	if q.Action == "reset" {
		s.observe(now, e.health.link.last, e.library)
	}
	if recheck {
		s.arm(now, e.library, false)
	}
	return nil
}

func (e *Engine) applyScene(q sceneRequest, now time.Time, current func() bool) {
	s := &e.health.scenes
	t := e.pendingScene(now)
	if t == nil || !q.Ready || !eq(t.nonce, q.Ticket) {
		return
	}
	// Consume before applying. A stale ticket, duplicate request or failed
	// validation can never repeatedly reopen network configuration.
	s.pending = nil
	b := s.prefs.match(s.current)
	if b == nil || b.Profile != t.target || (s.manual || b.Manual) && !t.approved || !current() {
		s.message = "当前网络已变化，本次未切换。"
		return
	}
	if !e.sceneProxySafe() {
		s.message = "检测到其他系统代理或入口恢复未完成，已保留当前配置。"
		return
	}
	if e.switchSceneProfile(t.target) != nil {
		s.message = "切换失败，已保留原配置。请检查关联配置，修正后再试。"
		return
	}
	s.message = "已根据当前网络切换配置。"
}

// Keep the same atomic save-before-apply path as a library switch. No
// subscription download, listener, capture, certificate or VPN operation.
func (e *Engine) switchSceneProfile(id string) error {
	l := e.copyLibrary()
	next, previous := l.find(id), l.find(l.Active)
	if next == nil || previous == nil || next.Saved == nil || next.ID == l.Active {
		return staleLibrary
	}
	p, old := *next.Saved, e.profile
	previous.Saved = &old
	l.Active, next.Saved = id, nil
	return e.applyLibrary(p, true, &l)
}

func (e *Engine) scenesAPI(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodGet {
		e.mu.Lock()
		overview := e.sceneView()
		e.mu.Unlock()
		send(w, overview, nil)
		return
	}
	if r.Method != http.MethodPost {
		http.Error(w, "GET/POST", 405)
		return
	}
	var q sceneRequest
	d := json.NewDecoder(http.MaxBytesReader(w, r.Body, 2048))
	d.DisallowUnknownFields()
	if d.Decode(&q) != nil || d.Decode(&struct{}{}) != io.EOF {
		send(w, nil, errors.New("网络关联请求无效"))
		return
	}
	e.mu.Lock()
	if q.Action == "apply" {
		e.applyScene(q, time.Now(), e.sceneLinkCurrent)
		e.mu.Unlock()
		send(w, map[string]bool{"checked": true}, nil)
		return
	}
	err := e.editScene(q, time.Now(), e.sceneLinkCurrent)
	overview := e.sceneView()
	e.mu.Unlock()
	send(w, overview, err)
}

func decodeAndroidScene(key string) (out [32]byte, manual bool) {
	if len(key) != 65 || (key[0] != 's' && key[0] != 'm') {
		return out, false
	}
	decoded, err := hex.DecodeString(key[1:])
	if err != nil {
		return out, false
	}
	copy(out[:], decoded)
	return out, key[0] == 'm'
}
