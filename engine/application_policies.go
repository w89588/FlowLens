package engine

import (
	"errors"
	"fmt"
	"slices"
	"strings"
	"unicode"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	RC "github.com/metacubex/mihomo/rules/common"
	"github.com/metacubex/mihomo/rules/wrapper"
)

const appPolicies = "app-policies"

type applicationPolicy struct {
	Process string `json:"process"`
	Target  string `json:"target"`
	Capture bool   `json:"capture"`
}

// Decode both editor JSON and encrypted backups through the same validator.
// Exact process names only. A blank target means use normal routing.
func applicationPolicies(v any) ([]applicationPolicy, error) {
	if v == nil {
		return []applicationPolicy{}, nil
	}
	rows, ok := v.([]any)
	if !ok || len(rows) > 512 {
		return nil, errors.New("应用分流最多支持 512 个进程或包名")
	}
	out := make([]applicationPolicy, 0, len(rows))
	seen := map[string]bool{}
	for i, row := range rows {
		x, ok := row.(map[string]any)
		process, pOK := x["process"].(string)
		target, tOK := x["target"].(string)
		capture, cOK := x["capture"].(bool)
		name := strings.TrimSpace(process)
		key := strings.ToLower(name)
		if !ok || len(x) != 3 || !pOK || !tOK || !cOK || name == "" || name != process || len(name) > 512 || strings.ContainsAny(name, ",，:/\\*?") || strings.IndexFunc(name, unicode.IsControl) >= 0 || strings.HasPrefix(strings.ToUpper(name), "UID ") {
			return nil, fmt.Errorf("应用分流[%d] 请填写准确的进程名或包名，不含路径、通配符或 UID", i)
		}
		if seen[key] {
			return nil, fmt.Errorf("应用分流[%d] 进程名重复", i)
		}
		if strings.TrimSpace(target) != target || strings.ContainsAny(target, ",\r\n") || len(target) > 1024 || strings.IndexFunc(target, unicode.IsControl) >= 0 {
			return nil, fmt.Errorf("应用分流[%d] 目标策略无效", i)
		}
		if target == "" && !capture {
			return nil, fmt.Errorf("应用分流[%d] 未选择出口或抓包，请移除空记录", i)
		}
		seen[key] = true
		out = append(out, applicationPolicy{name, target, capture})
	}
	return out, nil
}

// Keep the user-owned layer outside raw.Rule. A subscription update, manual
// rule reorder or a template must never duplicate it or freeze the source.
func prependApplicationRules(cfg *config.Config, raw *config.RawConfig, p Profile) error {
	list, err := applicationPolicies(p.Overrides[appPolicies])
	if err != nil || len(list) == 0 {
		return err
	}
	groups := map[string]bool{"DIRECT": true, "REJECT": true}
	for _, g := range raw.ProxyGroup {
		groups[str(g["name"])] = true
	}
	prefix := make([]C.Rule, 0, len(list)+len(cfg.Rules))
	for i, x := range list {
		if x.Target == "" {
			continue
		}
		if !groups[x.Target] || cfg.Proxies[x.Target] == nil {
			return fmt.Errorf("应用分流[%d] 引用的策略组已不存在，请重新选择", i)
		}
		r, problem := RC.NewProcess(x.Process, x.Target, C.ProcessName)
		if problem != nil {
			return fmt.Errorf("应用分流[%d] 无法解析进程名", i)
		}
		prefix = append(prefix, wrapper.NewRuleWrapper(r))
	}
	cfg.Rules = append(prefix, cfg.Rules...)
	return nil
}

func captureApplications(p Profile) []string {
	var apps []string
	rows, err := applicationPolicies(p.Overrides[appPolicies])
	if err != nil {
		return nil
	}
	for _, x := range rows {
		if x.Capture {
			apps = append(apps, x.Process)
		}
	}
	slices.Sort(apps)
	return apps
}

func (e *Engine) checkAppScope(c Capture) error {
	if c.ProfileID == "" {
		return nil
	}
	if c.ProfileID != e.library.Active || c.Mode != "scope" || len(c.Hosts) > 0 || len(c.Apps) == 0 || c.Decrypt != nil || !slices.Equal(captureApplications(e.profile), c.Apps) {
		return errors.New("应用抓包名单或配置已变化，请重新核对后开启")
	}
	return nil
}

// Only a confirmed snapshot may capture. A profile switch or a changed list
// must not silently authorize a different set of applications.
func (e *Engine) reconcileAppScope() {
	if c := e.capture.Load(); c != nil && c.ProfileID != "" && e.checkAppScope(*c) != nil {
		if err := e.setCapture(Capture{Mode: "off"}); err != nil {
			e.capture.Store(&Capture{Mode: "off"})
			e.warning = "已停止应用抓包，请检查 HTTPS 设置"
		}
	}
}
