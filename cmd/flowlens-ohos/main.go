//go:build linux && !android && ohos

// FlowLens' HarmonyOS host links the same in-process engine as the desktop.
// ArkTS only receives responses for named local operations, never a bearer
// token, an arbitrary URL or a native file handle.
package main

/*
#cgo LDFLAGS: -lace_napi.z
*/
import "C"

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/mintfog/sniffy/procs/engine"
)

var host struct {
	sync.Mutex
	core        *engine.Engine
	Base, Token string
}
var local = http.Client{
	Transport:     &http.Transport{Proxy: nil, MaxIdleConnsPerHost: 2},
	Timeout:       60 * time.Second,
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
}
var reads = map[string]string{
	"status": "/procs/status", "dashboard": "/procs/dashboard",
	"profiles": "/procs/library", "nodes": "/procs/nodes",
	"sessions": "/api/sessions?page=1&pageSize=50",
}
var writes = map[string]string{
	"start": "/procs/start", "stop": "/procs/stop", "port": "/procs/port",
	"mode": "/procs/mode", "select": "/procs/select",
	"library": "/procs/library", "capture": "/procs/capture", "clear": "/procs/clear",
}

func failure(msg string) string {
	b, _ := json.Marshal(map[string]any{"success": false, "message": msg})
	return string(b)
}

func invoke(action, payload string) string {
	host.Lock()
	defer host.Unlock()
	if action == "init" {
		if host.core == nil {
			if !filepath.IsAbs(payload) || filepath.Clean(payload) != payload {
				return failure("应用目录无效")
			}
			if err := os.Setenv("HOME", payload); err != nil {
				return failure("无法设置沙箱目录")
			}
			if err := os.Setenv("TMPDIR", payload); err != nil {
				return failure("无法设置临时目录")
			}
			core, err := engine.New(payload)
			if err != nil {
				return failure("内核启动失败 " + err.Error())
			}
			var ep struct{ Base, Token string }
			if json.Unmarshal([]byte(core.Endpoint()), &ep) != nil {
				core.Close()
				return failure("无法连接本机内核")
			}
			host.core, host.Base, host.Token = core, ep.Base, ep.Token
		}
		action = "status"
	}
	if host.core == nil {
		return failure("内核尚未启动")
	}
	method, path := http.MethodGet, reads[action]
	var body io.Reader
	if path == "" {
		method, path = http.MethodPost, writes[action]
		if path == "" || !json.Valid([]byte(payload)) {
			return failure("不支持的操作")
		}
		if action == "start" {
			var cmd struct {
				Port int  `json:"port"`
				LAN  bool `json:"lan"`
			}
			if json.Unmarshal([]byte(payload), &cmd) != nil || cmd.Port < 1024 || cmd.Port > 65535 || cmd.LAN {
				return failure("本机端口须为 1024–65535")
			}
			b, _ := json.Marshal(cmd)
			payload = string(b)
		}
		body = bytes.NewBufferString(payload)
	}
	req, err := http.NewRequest(method, host.Base+path, body)
	if err != nil {
		return failure("请求无效")
	}
	req.Header.Set("Authorization", "Bearer "+host.Token)
	req.Header.Set("Content-Type", "application/json")
	resp, err := local.Do(req)
	if err != nil {
		return failure("无法连接本机内核，请重试")
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20+1))
	if err != nil || len(data) > 8<<20 || !json.Valid(data) {
		return failure("内核响应过大或不可用")
	}
	return string(data)
}

//export FlowLensInvoke
func FlowLensInvoke(action, payload *C.char) *C.char {
	return C.CString(invoke(C.GoString(action), C.GoString(payload)))
}
func main() {}
