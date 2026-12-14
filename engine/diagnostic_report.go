package engine

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"runtime"
	"sync"
	"time"
)

// Closed vocabulary only. Never store paths, request parameters, errors,
// profile data, traffic or peer/device identifiers in this diagnostic log.
var reportActions = map[string]string{
	"/flowlens/start": "启动代理", "/flowlens/stop": "停止代理", "/flowlens/entry": "更换网络入口",
	"/flowlens/system": "设置系统代理", "/flowlens/tun": "设置 TUN", "/flowlens/port": "设置代理端口",
	"/flowlens/tun-service": "管理 TUN 系统服务",
	"/flowlens/startup":     "调整启动设置", "/flowlens/profile": "应用配置", "/flowlens/refresh": "更新订阅",
	"/flowlens/mode": "切换分流模式", "/flowlens/select": "选择策略", "/flowlens/capture": "调整抓包范围",
	"/flowlens/clear": "清空会话", "/flowlens/config": "编辑配置",
	"/flowlens/network": "更改网络选项", "/flowlens/geo": "更新地理数据", "/flowlens/backup": "备份或恢复配置",
	"/flowlens/https": "调整 HTTPS 调试", "/flowlens/resident": "更改常驻设置", "/flowlens/startup-resume": "恢复网络入口",
	"library/create": "新增配置", "library/switch": "切换配置", "library/delete": "删除配置", "library/refresh": "更新配置库订阅",
	"library/auto": "调整自动更新", "library/rename": "重命名配置", "library/merge": "合并配置", "library/remerge": "重新汇入配置",
	"library/rollback": "回滚配置", "library/clear-history": "清空配置历史",
	"workspace/enable": "调整会话存档", "workspace/clean": "清理会话存档", "workspace/save": "保存项目或方案",
	"workspace/delete": "删除项目或方案", "workspace/apply": "应用项目或方案",
}

const reportLimit = 200

type reportEvent struct {
	At      int64  `json:"at"`
	Action  string `json:"action"`
	Success bool   `json:"success"`
}
type diagnosticReport struct {
	mu          sync.Mutex
	events      [reportLimit]reportEvent
	next, count int
}

func (e *Engine) logAction(key string, err error) {
	label, ok := reportActions[key]
	if !ok {
		return
	}
	r := &e.report
	r.mu.Lock()
	defer r.mu.Unlock()
	r.events[r.next] = reportEvent{At: time.Now().UnixMilli(), Action: label, Success: err == nil}
	r.next = (r.next + 1) % reportLimit
	r.count = min(r.count+1, reportLimit)
}

type reportData struct {
	Version      string        `json:"version"`
	OS           string        `json:"os"`
	Architecture string        `json:"architecture"`
	GeneratedAt  int64         `json:"generatedAt"`
	Running      bool          `json:"running"`
	Events       []reportEvent `json:"events"`
}

func (e *Engine) collectReport(clearLog bool) reportData {
	r := &e.report
	r.mu.Lock()
	defer r.mu.Unlock()
	if clearLog {
		clear(r.events[:])
		r.next, r.count = 0, 0
	}
	rows := make([]reportEvent, r.count)
	for i := range rows {
		rows[i] = r.events[(r.next+reportLimit-i-1)%reportLimit]
	}
	osName := runtime.GOOS
	if mobileTunnel && osName == "linux" {
		osName = "harmonyos"
	}
	return reportData{Version: Version, OS: osName, Architecture: runtime.GOARCH, GeneratedAt: time.Now().UnixMilli(), Running: e.proxyPort.Load() != 0, Events: rows}
}
func (e *Engine) reportAPI(w http.ResponseWriter, r *http.Request) {
	clearLog := false
	switch r.Method {
	case http.MethodGet:
	case http.MethodPost:
		d := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024))
		d.DisallowUnknownFields()
		var request struct{ Action string }
		if d.Decode(&request) != nil || d.Decode(&struct{}{}) != io.EOF || request.Action != "clear" {
			send(w, nil, errors.New("只支持清空操作日志"))
			return
		}
		clearLog = true
	default:
		http.Error(w, "GET / POST", http.StatusMethodNotAllowed)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	send(w, e.collectReport(clearLog), nil)
}
