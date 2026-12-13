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
)

// These are display filters, not the capture policy. Never hand them to the
// remote device or use a malformed file as permission to show all sessions.
type displayFilters map[string][]string

func parseFilters(r io.Reader) (displayFilters, error) {
	var filters displayFilters
	d := json.NewDecoder(r)
	invalid := errors.New("过滤策略格式无效，请重新设置")
	if d.Decode(&filters) != nil || filters == nil || d.Decode(&struct{}{}) != io.EOF {
		return nil, invalid
	}
	for k, v := range filters {
		switch k {
		case "apps", "hosts", "methods", "statuses", "paths", "excludeApps", "excludeHosts", "excludeMethods", "excludeStatuses", "excludePaths":
		default:
			return nil, invalid
		}
		if v == nil || len(v) > 512 {
			return nil, invalid
		}
		for _, s := range v {
			if strings.TrimSpace(s) == "" || len(s) > 1024 {
				return nil, invalid
			}
		}
	}
	return filters, nil
}

const filtersFile = "capture-filters.json"

func (e *Engine) readCaptureFilters() (displayFilters, error) {
	file, err := os.Open(filepath.Join(e.home, filtersFile))
	if errors.Is(err, os.ErrNotExist) {
		return displayFilters{}, nil
	}
	if err != nil {
		return nil, err
	}
	defer file.Close()
	return parseFilters(file)
}

func (e *Engine) captureFilters(w http.ResponseWriter, r *http.Request) {
	e.mu.Lock()
	defer e.mu.Unlock()
	var filters displayFilters
	var err error
	switch r.Method {
	case "GET":
		filters, err = e.readCaptureFilters()
	case "POST":
		filters, err = parseFilters(http.MaxBytesReader(w, r.Body, 512<<10))
		if err == nil {
			err = e.storePreference(filtersFile, filters)
		}
	default:
		http.Error(w, "method not allowed", 405)
		return
	}
	send(w, filters, err)
}

func (e *Engine) storePreference(name string, value any) error {
	f, err := os.CreateTemp(e.home, ".config-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	err = json.NewEncoder(f).Encode(value)
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(f.Name(), filepath.Join(e.home, name))
}

func readPreferredPort(home string) int {
	var port int
	if b, err := os.ReadFile(filepath.Join(home, "port.json")); err == nil && json.Unmarshal(b, &port) == nil && port >= 1024 && port <= 65535 {
		return port
	}
	return 17891
}

func (e *Engine) setPort(p int) error {
	if e.listener != nil {
		return errors.New("请先停止代理")
	}
	if p < 1024 || p > 65535 {
		return errors.New("请输入 1024–65535 的端口")
	}
	if err := e.storePreference("port.json", p); err != nil {
		return err
	}
	e.preferredPort = p
	return nil
}

// Keep the three existing persisted values readable on upgrade. The mixed
// listener and its LAN binding are independent of both takeover switches.
type entryState struct{ system, tun bool }

func (e *Engine) activeEntry() entryState {
	return entryState{system: e.platform.system, tun: e.tunActive()}
}

func (s entryState) mode() string {
	switch {
	case s.system && s.tun:
		return "both"
	case s.system:
		return "system"
	case s.tun:
		return "tun"
	default:
		return "manual"
	}
}

func parseEntry(mode string) (entryState, bool) {
	s := entryState{system: mode == "system" || mode == "both", tun: mode == "tun" || mode == "both"}
	return s, mode == "manual" || s.system || s.tun
}

// Engine.mu covers the read and the write. Never derive the other switch
// from a possibly stale UI snapshot.
func (e *Engine) setEntryEnabled(name string, on bool) error {
	if on {
		if e.resident.recovery {
			return errors.New("请先恢复 Windows 系统代理，再开启网络入口")
		}
		if e.listener == nil {
			return errors.New("请先启动代理")
		}
	}
	switch name {
	case "system":
		return e.setSystem(on)
	case "tun":
		if on && e.managingService {
			return errors.New("正在管理 TUN 服务，请稍后再切换")
		}
		return e.setTun(on)
	default:
		return errors.New("无效的网络入口")
	}
}

// /entry sets an exact combination for the manual reset and older clients.
// Add the requested entry before releasing a working one. A failed addition
// must not disconnect the existing entry or touch its restoration journal.
func (e *Engine) switchEntry(next string) error {
	want, ok := parseEntry(next)
	if !ok {
		return errors.New("无效的网络入口")
	}
	return transitionEntry(e.activeEntry(), want, e.setEntryEnabled)
}

func transitionEntry(current, want entryState, set func(string, bool) error) error {
	if !want.system && !want.tun {
		// Also recover an interrupted proxy journal with no live system flag.
		return errors.Join(set("system", false), set("tun", false))
	}
	if current == want {
		return nil
	}
	if current.system == want.system {
		return set("tun", want.tun)
	}
	if current.tun == want.tun {
		return set("system", want.system)
	}
	first, second, enableSecond := "system", "tun", want.tun
	if !want.system {
		first, second, enableSecond = "tun", "system", false
	}
	if err := set(first, true); err != nil {
		return err
	}
	if err := set(second, enableSecond); err != nil {
		if restore := set(first, false); restore != nil {
			return fmt.Errorf("切换失败 %v，撤销新入口失败 %w", err, restore)
		}
		return err
	}
	return nil
}
