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

func (e *Engine) captureFilters(w http.ResponseWriter, r *http.Request) {
	const filename = "capture-filters.json"
	e.mu.Lock()
	defer e.mu.Unlock()
	var filters displayFilters
	var err error
	switch r.Method {
	case "GET":
		file, readErr := os.Open(filepath.Join(e.home, filename))
		if errors.Is(readErr, os.ErrNotExist) {
			send(w, displayFilters{}, nil)
			return
		}
		if readErr != nil {
			send(w, nil, readErr)
			return
		}
		defer file.Close()
		filters, err = parseFilters(file)
	case "POST":
		filters, err = parseFilters(http.MaxBytesReader(w, r.Body, 512<<10))
		if err == nil {
			err = e.storePreference(filename, filters)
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

// Entry changes are serialized by Engine.mu, including legacy API clients.
func (e *Engine) switchEntry(next string) error {
	if e.resident.recovery {
		if next != "manual" {
			return errors.New("请先恢复 Windows 系统代理，再切换入口")
		}
		return e.setSystem(false)
	}
	current := "manual"
	if e.platform.system {
		current = "system"
	}
	if e.tunActive() {
		current = "tun"
	}
	if next != "manual" && next != "system" && next != "tun" {
		return errors.New("无效的网络入口")
	}
	if next == current {
		return nil
	}
	if next != "manual" && e.listener == nil {
		return errors.New("请先启动代理")
	}
	if next == "tun" {
		if e.managingService {
			return errors.New("正在管理 TUN 服务，请稍后再切换")
		}
		if err := checkTunAccess(); err != nil {
			return err
		}
	}
	return transitionEntry(current, next, e.setSystem, func(on bool) error {
		if on && e.resident.recovery {
			return errors.New("系统代理恢复尚未完成，已暂停启用 TUN")
		}
		return e.setTun(on)
	})
}

func transitionEntry(current, next string, system, tun func(bool) error) error {
	change := func(name string, on bool) error {
		switch name {
		case "system":
			return system(on)
		case "tun":
			return tun(on)
		}
		return nil
	}
	if err := change(current, false); err != nil {
		return err
	}
	if err := change(next, true); err != nil {
		if restore := change(current, true); restore != nil {
			return fmt.Errorf("切换失败 %v，恢复原入口失败 %w", err, restore)
		}
		return err
	}
	return nil
}
