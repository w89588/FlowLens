//go:build linux && fnos

package engine

import (
	_ "embed"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"

	"github.com/metacubex/mihomo/tunnel"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

//go:embed fnos.html
var fnPage []byte

// FnOS is mounted exclusively on the package's private gateway socket.
// Never forward arbitrary browser requests to the local desktop API.
func (e *Engine) FnOS(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Content-Security-Policy", "default-src 'none'; frame-ancestors 'self'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'")
	_, err := strconv.ParseUint(r.Header.Get("X-Trim-Userid"), 10, 32)
	if err != nil || r.Header.Get("X-Trim-Isadmin") != "true" {
		http.Error(w, "仅限飞牛管理员", 403)
		return
	}
	const root = "/app/flowlens"
	if r.Method == "GET" && (r.URL.Path == root || r.URL.Path == root+"/") {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Write(fnPage)
		return
	}
	if r.URL.Path != root+"/api" {
		http.NotFound(w, r)
		return
	}
	if r.Method == "GET" {
		e.mu.Lock()
		defer e.mu.Unlock()
		up, down := statistic.DefaultManager.Now()
		send(w, map[string]any{"version": Version, "port": e.proxyPort.Load(), "lan": e.lanActive(), "mode": tunnel.Mode().String(), "upload": up, "download": down, "warning": e.warning}, nil)
		return
	}
	if r.Method != "POST" || r.Header.Get("X-FlowLens") != "1" || r.Header.Get("Content-Type") != "application/json" {
		http.Error(w, "denied", 403)
		return
	}
	var cmd struct {
		Action string
		Port   int
		LAN    bool
		YAML   string
	}
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 16<<20)).Decode(&cmd) != nil {
		http.Error(w, "请求格式错误或过大", 400)
		return
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	switch cmd.Action {
	case "start":
		if cmd.Port < 1024 || cmd.Port > 65535 {
			err = errors.New("端口范围为 1024–65535")
		} else {
			err = e.start(cmd.Port, cmd.LAN)
		}
	case "stop":
		err = e.stopNetwork()
	case "apply":
		if e.listener != nil {
			err = errors.New("请先停止代理")
		} else if err = e.apply(Profile{YAML: cmd.YAML}, true); err == nil {
			e.warning = ""
		}
	default:
		err = errors.New("未知操作")
	}
	send(w, nil, err)
}
