package engine

import (
	"fmt"
	"github.com/metacubex/mihomo/config"
	RC "github.com/metacubex/mihomo/rules/common"
	"github.com/metacubex/mihomo/tunnel"
	"slices"
	"strings"
)

type configFinding struct {
	Level   string `json:"level"`
	Section int    `json:"section"`
	Row     int    `json:"row"`
	Message string `json:"message"`
}

// Never echo arbitrary rule payloads, URLs or node names. Section and row
// point into the same immutable draft that was just sent by the editor.
func inspectProfile(p Profile, raw *config.RawConfig, validation error) map[string]any {
	issues := []configFinding{}
	total := 0
	add := func(level string, section, row int, message string) {
		total++
		if len(issues) < 60 {
			issues = append(issues, configFinding{level, section, row, message})
		}
	}
	if validation != nil {
		msg := validation.Error()
		tab := 3
		switch {
		case strings.Contains(msg, "应用分流"):
			tab = 6
		case strings.Contains(msg, "dns"):
			tab = 4
		case strings.Contains(msg, "proxy-groups") || strings.Contains(msg, "代理组"):
			tab = 2
		case strings.Contains(msg, "proxies") || strings.Contains(msg, "节点"):
			tab = 1
		}
		add("error", tab, -1, msg)
	}
	if len(raw.Proxy) == 0 && len(raw.ProxyProvider) == 0 {
		add("info", 1, -1, "还没有代理节点。需要代理时请先导入订阅或添加节点。")
	}
	known := map[string]bool{"DIRECT": true, "REJECT": true, "REJECT-DROP": true, "PASS": true, "PASS-RULE": true, "COMPATIBLE": true, "GLOBAL": true}
	for _, v := range raw.Proxy {
		known[str(v["name"])] = true
	}
	for _, g := range raw.ProxyGroup {
		known[str(g["name"])] = true
	}
	for i, g := range raw.ProxyGroup {
		members, _ := stringList(g["proxies"])
		providers, _ := stringList(g["use"])
		for _, m := range members {
			if !known[m] {
				add("warning", 2, i, "成员中存在未定义的节点或策略组，请重新选择。")
				break
			}
		}
		for _, k := range providers {
			if raw.ProxyProvider[k] == nil {
				add("error", 2, i, "引用的节点提供器不存在，请检查订阅或移除该来源。")
				break
			}
		}
		if selected := p.Selections[str(g["name"])]; selected != "" && str(g["type"]) == "select" && len(providers) == 0 && g["include-all"] != true && g["include-all-proxies"] != true && g["include-all-providers"] != true && !slices.Contains(members, selected) {
			add("warning", 2, i, "上次选择的节点已不在本组，请到代理节点重新选择。")
		}
	}
	appTargets := map[string]string{}
	apps, _ := applicationPolicies(p.Overrides[appPolicies])
	for _, x := range apps {
		if x.Target != "" {
			appTargets[strings.ToLower(x.Process)] = x.Target
		}
	}
	seen := map[string]int{}
	last := -1
	for i, line := range raw.Rule {
		kind, payload, target, _ := RC.ParseRulePayload(line, true)
		if kind == "PROCESS-NAME" && appTargets[strings.ToLower(payload)] != "" {
			add("info", 3, i, "同一进程已设置应用分流，应用分流优先于此规则。")
		}
		if last >= 0 {
			add("warning", 3, i, fmt.Sprintf("第 %d 条 MATCH 在前，后续 %d 条规则可能无法生效。请将兜底规则移至末尾。", last+1, len(raw.Rule)-i))
			break
		}
		if kind == "MATCH" && target != "PASS" {
			last = i
		}
		if kind == "RULE-SET" && raw.RuleProvider[payload] == nil {
			add("error", 3, i, "找不到对应规则集，请检查提供器或换用本地规则集。")
		}
		key := ruleIdentity(line)
		if first, ok := seen[key]; ok {
			_, _, prev, _ := RC.ParseRulePayload(raw.Rule[first], true)
			if prev == target {
				add("warning", 3, i, fmt.Sprintf("与第 %d 条规则重复，检查后可删除。", first+1))
			} else if prev != "PASS" {
				add("warning", 3, i, fmt.Sprintf("与第 %d 条条件相同但出口不同，较早命中的规则优先。", first+1))
			}
		} else {
			seen[key] = i
		}
	}
	if raw.Mode != tunnel.Rule {
		add("info", 0, -1, "当前分流模式跳过规则列表。要使用分流规则，请切换为规则模式。")
	} else if last < 0 {
		add("warning", 3, -1, "没有 MATCH 兜底，未命中规则时流量会直连。")
	}
	if !raw.DNS.Enable && (len(raw.DNS.Fallback) > 0 || raw.DNS.NameServerPolicy != nil && raw.DNS.NameServerPolicy.Len() > 0) {
		add("info", 4, -1, "内核 DNS 已关闭，配置的域名解析策略或备用服务器不会使用。")
	}
	if raw.DNS.Enable && raw.DNS.IPv6 && !raw.IPv6 {
		add("warning", 4, -1, "DNS 返回 IPv6 地址，但网络配置关闭了 IPv6，请核对两处设置。")
	}
	if !p.Follow && p.URL != "" && (p.Overrides["rules"] != nil || p.Overrides["proxy-groups"] != nil) {
		add("info", 0, -1, "订阅使用固定列表。要接收新规则和新组，可开启跟随订阅更新。")
	}
	return map[string]any{"valid": validation == nil, "issues": issues, "count": total}
}
