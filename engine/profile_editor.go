package engine

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"net/http"
	"net/url"
	"slices"
	"sort"
	"strconv"
	"strings"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

type editorRequest struct {
	Compare      []routeSample
	TrialAction  string
	TrialSeconds int
	TrialUntil   int64
	Restore      []string
	Sample       *routeSample
	Revision     string
	CheckOnly    bool
	Inspect      bool
	Reset        bool
	Follow       *bool
	Changes      map[string]any
}

// Called with Engine.mu held. The quick selector and the visual editor must
// agree on the policy that survives a restart or subscription refresh.
func (e *Engine) setProfileMode(mode string) error {
	m, ok := tunnel.ModeMapping[mode]
	if !ok {
		return errors.New("分流模式无效")
	}
	p := e.profile
	p.Overrides = maps.Clone(p.Overrides)
	if p.Overrides == nil {
		p.Overrides = map[string]any{}
	}
	p.Overrides["mode"] = mode
	if err := e.save(p); err != nil {
		return errors.New("无法保存分流模式，请检查磁盘空间与目录权限")
	}
	e.profile = p
	if e.liveConfig != nil {
		e.liveConfig.General.Mode = m
	}
	tunnel.SetMode(m)
	return nil
}

func (e *Engine) configEditor(w http.ResponseWriter, r *http.Request) {
	var req editorRequest
	switch r.Method {
	case http.MethodPost:
		dec := json.NewDecoder(r.Body)
		dec.DisallowUnknownFields()
		if dec.Decode(&req) != nil || dec.Decode(&struct{}{}) != io.EOF {
			send(w, nil, errors.New("配置编辑请求格式错误"))
			return
		}
	case http.MethodGet:
	default:
		http.Error(w, "GET / POST", http.StatusMethodNotAllowed)
		return
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	p := e.profile
	raw, err := rawProfile(p)
	if err != nil {
		send(w, nil, err)
		return
	}
	active := raw
	view, secrets := e.profileView(p, raw)
	if r.Method == http.MethodGet {
		send(w, view, nil)
		return
	}
	if req.Revision != view["revision"] {
		send(w, nil, errors.New("配置已变更，请重新加载后再保存"))
		return
	}
	if req.TrialAction != "" {
		if e.trial == nil || req.TrialUntil != e.trialUntil() || req.CheckOnly || req.Reset || len(req.Changes) > 0 || len(req.Restore) > 0 || req.Follow != nil || req.TrialSeconds != 0 || (req.TrialAction != "keep" && req.TrialAction != "revert") {
			send(w, nil, errors.New("试运行状态已变更，请重新载入"))
			return
		}
		if err = e.finishTrial(req.TrialAction == "keep"); err != nil {
			send(w, nil, err)
			return
		}
		raw, err = rawProfile(e.profile)
		if err != nil {
			send(w, nil, err)
			return
		}
		view, _ = e.profileView(e.profile, raw)
		send(w, view, nil)
		return
	}
	if e.trial != nil && (!req.CheckOnly || req.TrialSeconds != 0) {
		send(w, nil, errTrialActive)
		return
	}
	if req.TrialSeconds != 0 && (req.CheckOnly || req.Reset || req.TrialSeconds < 30 || req.TrialSeconds > 300) {
		send(w, nil, errors.New("试运行时长应为 30 至 300 秒"))
		return
	}
	renamed := groupRenames(req.Changes["proxy-groups"], false)
	if req.Reset || slices.Contains(req.Restore, "proxy-groups") {
		renamed = groupRenames(p.Overrides["proxy-groups"], true)
	}
	for k, v := range groupRenames(req.Changes[localNodes], false) {
		renamed[k] = v
	}
	p.Selections = migrateSelections(p.Selections, renamed)
	if len(req.Restore) > 0 {
		if req.Reset || len(req.Changes) != 0 || req.Follow != nil {
			send(w, nil, errors.New("请单独还原指定覆盖项"))
			return
		}
		p.Overrides = maps.Clone(p.Overrides)
		for _, key := range req.Restore {
			if _, ok := p.Overrides[key]; !ok {
				send(w, nil, errors.New("覆盖项已变化，请重新载入"))
				return
			}
			delete(p.Overrides, key)
		}
	}
	if req.Follow != nil {
		if p.URL == "" || req.Reset {
			send(w, nil, errors.New("仅订阅配置可以修改更新策略"))
			return
		}
		p.Follow = *req.Follow
	}
	if req.Reset {
		if len(req.Changes) != 0 {
			send(w, nil, errors.New("还原时请勿同时提交编辑"))
			return
		}
		p.Overrides = nil
	} else {
		p.Overrides, err = editOverrides(p.Overrides, req.Changes, view, secrets)
		if err != nil {
			send(w, nil, err)
			return
		}
	}
	raw, err = rawProfile(p)
	if err != nil {
		send(w, nil, err)
		return
	}
	var sim map[string]any
	if (req.Sample != nil || req.Inspect || req.Compare != nil) && !req.CheckOnly {
		send(w, nil, errors.New("连接回放只能用于预检"))
		return
	}
	if req.CheckOnly {
		previous := config.GetProxyNameList()
		defer config.SetProxyNameList(previous)
		var cfg *config.Config
		cfg, err = compileProfile(p)
		if req.Compare != nil && err == nil {
			if req.Sample != nil || req.Inspect || len(req.Compare) == 0 || len(req.Compare) > 8 {
				send(w, nil, errors.New("请选择 1 至 8 个目标对比出口"))
				return
			}
			before, problem := compileProfile(e.profile)
			if problem != nil {
				send(w, nil, problem)
				return
			}
			rows := make([]any, 0, len(req.Compare))
			for i, s := range req.Compare {
				s.Trace = true
				current, a := e.simulate(before, s, active, active)
				next, b := e.simulateSelection(cfg, s, raw, active, p.Selections)
				if a != nil || b != nil {
					send(w, nil, fmt.Errorf("第 %d 行目标无效，请填写域名或 IP", i+1))
					return
				}
				rows = append(rows, map[string]any{"before": current, "after": next})
			}
			send(w, map[string]any{"comparison": rows}, nil)
			return
		}
		if req.Inspect {
			send(w, inspectProfile(p, raw, err), nil)
			return
		}
		if err == nil && req.Sample != nil {
			sim, err = e.simulateSelection(cfg, *req.Sample, raw, active, p.Selections)
			if err == nil && (len(req.Changes) > 0 || req.Reset || len(req.Restore) > 0) {
				sample := *req.Sample
				sample.Trace = true
				current, problem := compileProfile(e.profile)
				if problem == nil {
					if before, problem := e.simulate(current, sample, active, active); problem == nil {
						sim["before"] = before
					}
				}
			}
		}
	} else if req.TrialSeconds != 0 {
		err = e.beginTrial(p, req.TrialSeconds)
	} else {
		err = e.apply(p, true)
		e.logAction("/flowlens/config", err)
	}
	if err != nil {
		send(w, nil, err)
		return
	}
	previousRevision := view["revision"]
	view, _ = e.profileView(p, raw)
	if req.CheckOnly {
		// The preview is the proposed result, but the active revision has not changed.
		view["revision"] = previousRevision
		if sim != nil {
			view["simulation"] = sim
		}
	}
	send(w, view, nil)
}

func (e *Engine) editorDigest(value string) string {
	h := hmac.New(sha256.New, []byte(e.token))
	io.WriteString(h, value)
	return hex.EncodeToString(h.Sum(nil))
}

// Opaque handles allow editing a different field without exposing a credential
// buried in a DNS URL, health check or unusual rule.
const hiddenPrefix = "⟪已隐藏-"

func (e *Engine) profileView(p Profile, raw *config.RawConfig) (map[string]any, map[string]string) {
	data, _ := json.Marshal(struct {
		YAML, URL, ID string
		Follow        bool
		Overrides     map[string]any
	}{p.YAML, p.URL, e.library.Active, p.Follow, p.Overrides})
	secrets := map[string]string{}
	mask := func(s string) string {
		v := hiddenPrefix + e.editorDigest(s)[:20] + "⟫"
		secrets[v] = s
		return v
	}
	endpoint := func(s string) string {
		if s == "" {
			return ""
		}
		if strings.ContainsAny(s, "@?#&") {
			return mask(s)
		}
		if strings.Contains(s, "://") {
			u, err := url.Parse(s)
			if err != nil || u.User != nil || (u.Path != "" && u.Path != "/" && u.Path != "/dns-query" && u.Path != "/generate_204") {
				return mask(s)
			}
		}
		return s
	}
	endpoints := func(v []string) []string {
		a := make([]string, len(v))
		for i, s := range v {
			a[i] = endpoint(s)
		}
		return a
	}
	local := localNodeView(p.Overrides[localNodes])
	proxies := make([]any, 0, len(raw.Proxy))
	for _, x := range raw.Proxy[:max(0, len(raw.Proxy)-len(local))] {
		server, _ := x["server"].(string)
		if strings.ContainsAny(server, "@?#/\\ \t\n") {
			server = "已隐藏"
		}
		port, _ := strconv.Atoi(fmt.Sprint(x["port"]))
		proxies = append(proxies, map[string]any{"name": str(x["name"]), "type": str(x["type"]), "server": server, "port": port})
	}
	sets, localNames := ruleSetView(p.Overrides[localSets])
	providers := []any{}
	addProviders := func(kind string, items map[string]map[string]any) {
		for _, name := range slices.Sorted(maps.Keys(items)) {
			if kind == "rule" && localNames[name] {
				continue
			}
			x := items[name]
			interval, _ := strconv.Atoi(fmt.Sprint(x["interval"]))
			providers = append(providers, map[string]any{"kind": kind, "name": name, "type": str(x["type"]), "behavior": str(x["behavior"]), "interval": interval})
		}
	}
	addProviders("proxy", raw.ProxyProvider)
	addProviders("rule", raw.RuleProvider)
	groups := []any{}
	for _, x := range raw.ProxyGroup {
		group := map[string]any{"name": str(x["name"]), "type": str(x["type"]), "originalName": str(x["name"]), "proxies": []string{}, "use": []string{}}
		for _, key := range []string{"proxies", "use"} {
			if values, ok := stringList(x[key]); ok {
				group[key] = values
			}
		}
		for _, key := range []string{"include-all", "include-all-proxies", "include-all-providers", "lazy"} {
			if val, ok := x[key].(bool); ok {
				group[key] = val
			}
		}
		for _, key := range []string{"interval", "tolerance"} {
			if val, err := strconv.Atoi(fmt.Sprint(x[key])); err == nil {
				group[key] = val
			}
		}
		for _, key := range []string{"url", "strategy", "filter", "exclude-filter"} {
			if val, ok := x[key].(string); ok {
				if key == "url" || strings.Contains(val, "://") {
					val = endpoint(val)
				}
				group[key] = val
			}
		}
		groups = append(groups, group)
	}
	rules := slices.Clone(raw.Rule)
	if rules == nil {
		rules = []string{}
	}
	for i, s := range rules {
		if strings.Contains(s, "://") || strings.HasPrefix(strings.ToUpper(s), "IN-USER,") {
			rules[i] = mask(s)
		}
	}
	fields := []string{}
	for k := range p.Overrides {
		fields = append(fields, k)
	}
	sort.Strings(fields)
	d := raw.DNS
	apps, _ := applicationPolicies(p.Overrides[appPolicies])
	name := ""
	var undo map[string]any
	if item := e.library.find(e.library.Active); item != nil {
		name = item.Name
		if len(item.History) > 0 {
			h := item.History[0]
			undo = map[string]any{"snapshot": h.ID, "at": h.At, "reason": h.Reason, "revision": e.library.Revision}
		}
	}
	return map[string]any{
		"trialUntil": e.trialUntil(), "undo": undo, "libraryRevision": e.library.Revision,
		"profileName": name, appPolicies: apps, "captureApps": captureApplications(p),
		localSets: sets, "follow": p.Follow, "usage": p.Usage, "profileId": e.library.Active,
		"revision": e.editorDigest(string(data)), "subscription": p.URL != "", "auto": p.Auto, "overrides": fields,
		"mode": raw.Mode.String(), "ipv6": raw.IPv6, "unified-delay": raw.UnifiedDelay, "tcp-concurrent": raw.TCPConcurrent,
		"proxies": proxies, localNodes: local, "providers": providers, "proxy-groups": groups, "rules": rules,
		"dns": map[string]any{"enable": d.Enable, "ipv6": d.IPv6, "enhanced-mode": d.EnhancedMode.String(),
			"nameserver-policy": dnsPolicyView(d, endpoints),
			"fallback-filter": map[string]any{"geoip": d.FallbackFilter.GeoIP, "geoip-code": d.FallbackFilter.GeoIPCode,
				"domain": d.FallbackFilter.Domain, "ipcidr": d.FallbackFilter.IPCIDR, "geosite": d.FallbackFilter.GeoSite},
			"nameserver": endpoints(d.NameServer), "fallback": endpoints(d.Fallback),
			"default-nameserver": endpoints(d.DefaultNameserver), "proxy-server-nameserver": endpoints(d.ProxyServerNameserver)},
	}, secrets
}

func str(v any) string { s, _ := v.(string); return s }
func stringList(v any) ([]string, bool) {
	if l, ok := v.([]string); ok {
		return l, true
	}
	l, ok := v.([]any)
	if !ok {
		return nil, false
	}
	out := make([]string, len(l))
	for i, s := range l {
		if out[i], ok = s.(string); !ok {
			return nil, false
		}
	}
	return out, true
}

func unmask(s string, secrets map[string]string) (string, error) {
	if value, ok := secrets[s]; ok {
		return value, nil
	}
	if strings.Contains(s, hiddenPrefix) {
		return "", errors.New("已隐藏的条目不能直接修改，请完整替换或重新加载")
	}
	return s, nil
}

func editOverrides(old, changes, view map[string]any, secrets map[string]string) (map[string]any, error) {
	result := maps.Clone(old)
	if result == nil {
		result = map[string]any{}
	}
	for key, value := range changes {
		switch key {
		case appPolicies:
			if value == nil {
				return nil, errors.New("应用分流应为数组")
			}
			rows, err := applicationPolicies(value)
			if err != nil {
				return nil, err
			}
			if len(rows) == 0 {
				delete(result, key)
			} else {
				result[key] = value
			}
		case localSets:
			rows, err := editSets(old[key], value)
			if err != nil {
				return nil, err
			}
			if len(rows) == 0 {
				delete(result, key)
			} else {
				result[key] = rows
			}
		case localNodes, "node-import":
			var rows []any
			var err error
			if key == "node-import" {
				if len(changes) != 1 {
					return nil, errors.New("批量导入与其他修改请分开应用")
				}
				rows, err = importNodes(str(value), old[localNodes])
			} else {
				rows, err = editLocalNodes(old[localNodes], value)
			}
			if err != nil {
				return nil, err
			}
			if len(rows) == 0 {
				delete(result, localNodes)
			} else {
				result[localNodes] = rows
			}
		case "ipv6", "unified-delay", "tcp-concurrent", "mode":
			result[key] = value
		case "rules":
			lines, ok := stringList(value)
			if !ok {
				return nil, errors.New("rules 应为规则列表")
			}
			for i, line := range lines {
				item, err := unmask(line, secrets)
				if err != nil {
					return nil, err
				}
				lines[i] = item
			}
			result[key] = lines
		case "dns":
			incoming, ok := value.(map[string]any)
			if !ok {
				return nil, errors.New("dns 设置格式错误")
			}
			prev, _ := old[key].(map[string]any)
			// Store outbound references against their subscription identities.
			// A round trip after A→B must not bind the former A to a different
			// group named B or lose the binding on a later rename.
			sourceNames := groupRenames(old["proxy-groups"], true)
			patch := maps.Clone(prev)
			if patch == nil {
				patch = map[string]any{}
			}
			for property, v := range incoming {
				if property == "nameserver-policy" {
					rows, err := editDNSPolicies(v, secrets)
					if err != nil {
						return nil, err
					}
					for _, item := range rows {
						row := item.(map[string]any)
						servers, _ := stringList(row["servers"])
						row["servers"] = renameDNSServers(servers, sourceNames)
					}
					v = rows
				} else if list, ok := stringList(v); ok {
					for i, line := range list {
						item, err := unmask(line, secrets)
						if err != nil {
							return nil, err
						}
						list[i] = item
					}
					v = renameDNSServers(list, sourceNames)
				}
				patch[property] = v
			}
			result[key] = patch
		case "proxy-groups":
			groups, err := editGroups(value, view[key], old[key], secrets)
			if err != nil {
				return nil, err
			}
			result[key] = groups
		default:
			return nil, errors.New("此配置项不允许通过可视编辑器修改")
		}
	}
	if aliases := groupRenames(changes["proxy-groups"], false); len(aliases) > 0 && changes["rules"] == nil {
		if previous, ok := stringList(result["rules"]); ok {
			rules := slices.Clone(previous)
			renameRuleTargets(rules, aliases)
			result["rules"] = rules
		}
	}
	return result, nil
}

func applyOverrides(raw *config.RawConfig, edits map[string]any) error {
	for k, v := range edits {
		switch k {
		case appPolicies:
			if _, err := applicationPolicies(v); err != nil {
				return err
			}
		case localSets:
			if err := appendRuleSets(raw, v); err != nil {
				return err
			}
		case localNodes:
			if err := appendLocalNodes(raw, v); err != nil {
				return err
			}
		case "ipv6", "unified-delay", "tcp-concurrent":
			val, ok := v.(bool)
			if !ok {
				return errors.New("开关值无效")
			}
			*map[string]*bool{"ipv6": &raw.IPv6, "unified-delay": &raw.UnifiedDelay, "tcp-concurrent": &raw.TCPConcurrent}[k] = val
		case "mode":
			m, ok := tunnel.ModeMapping[str(v)]
			if !ok {
				return errors.New("分流模式无效")
			}
			raw.Mode = m
		case "dns":
			dns, ok := v.(map[string]any)
			if !ok {
				return errors.New("dns 设置格式错误")
			}
			if err := applyDNS(&raw.DNS, dns); err != nil {
				return err
			}
		case "rules":
			list, ok := stringList(v)
			if !ok {
				return errors.New("rules 格式错误")
			}
			raw.Rule = slices.Clone(list)
		case "proxy-groups":
		default:
			return errors.New("不支持的本地覆盖项")
		}
	}
	if groups, ok := edits["proxy-groups"]; ok {
		return applyGroups(raw, groups, edits["rules"] != nil)
	}
	return nil
}

func applyDNS(d *config.RawDNS, patch map[string]any) error {
	for key, v := range patch {
		invalid := func() error { return fmt.Errorf("dns.%s 设置无效", key) }
		switch key {
		case "enable", "ipv6":
			b, ok := v.(bool)
			if !ok {
				return invalid()
			}
			if key == "enable" {
				d.Enable = b
			} else {
				d.IPv6 = b
			}
		case "fallback-filter":
			if err := applyFallback(&d.FallbackFilter, v); err != nil {
				return err
			}
		case "nameserver-policy":
			if err := applyDNSPolicies(d, v); err != nil {
				return err
			}
		case "enhanced-mode":
			m, ok := C.DNSModeMapping[str(v)]
			if !ok {
				return invalid()
			}
			d.EnhancedMode = m
		case "nameserver", "fallback", "default-nameserver", "proxy-server-nameserver":
			list, ok := stringList(v)
			if !ok {
				return invalid()
			}
			for _, value := range list {
				if strings.TrimSpace(value) == "" {
					return invalid()
				}
			}
			*map[string]*[]string{"nameserver": &d.NameServer, "fallback": &d.Fallback, "default-nameserver": &d.DefaultNameserver, "proxy-server-nameserver": &d.ProxyServerNameserver}[key] = list
		default:
			return errors.New("此 DNS 选项不由可视编辑器管理")
		}
	}
	if d.Enable && len(d.NameServer) == 0 {
		return errors.New("dns.nameserver 至少需要一台 DNS 服务器")
	}
	return nil
}
