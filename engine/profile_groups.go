package engine

import (
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"net/url"
	"slices"
	"strings"

	"github.com/dlclark/regexp2"
	"github.com/metacubex/mihomo/config"
	RC "github.com/metacubex/mihomo/rules/common"
)

func sameValue(a, b any) bool {
	x, _ := json.Marshal(a)
	y, _ := json.Marshal(b)
	return string(x) == string(y)
}

// An existing group keeps only its changed fields. On a subscription refresh
// other fields (including include-all, filters, icons and timeouts) come from
// the new subscription. Group order and deletions follow the edited list.
func editGroups(value, current, old any, secrets map[string]string) ([]any, error) {
	rows, ok := value.([]any)
	if !ok {
		return nil, errors.New("proxy-groups 应为数组")
	}
	views, _ := current.([]any)
	overlays, _ := old.([]any)
	existing := map[string]map[string]any{}
	patches := map[string]map[string]any{}
	for i, item := range views {
		v := item.(map[string]any)
		name := str(v["name"])
		existing[name] = v
		if i < len(overlays) {
			patches[name], _ = overlays[i].(map[string]any)
		}
	}
	result := make([]any, 0, len(rows))
	seen, used := map[string]bool{}, map[string]bool{}
	for i, v := range rows {
		row, ok := v.(map[string]any)
		name, original := strings.TrimSpace(str(row["name"])), str(row["originalName"])
		if !ok || name == "" || strings.ContainsAny(name, ",\r\n") || seen[name] {
			return nil, fmt.Errorf("proxy-groups[%d] 名称为空、重复或包含逗号", i)
		}
		seen[name] = true
		if original == "" && existing[name] != nil {
			original = name
		}
		if original != "" && (existing[original] == nil || used[original]) {
			return nil, fmt.Errorf("proxy-groups[%d] 原组不存在或被重复使用", i)
		}
		used[original] = true
		patch := maps.Clone(patches[original])
		if patch == nil {
			patch = map[string]any{"originalName": original}
		}
		patch["name"] = name
		for key, x := range row {
			if key == "name" || key == "originalName" || sameValue(x, existing[original][key]) {
				continue
			}
			switch key {
			case "type":
				if !slices.Contains([]string{"select", "url-test", "fallback", "load-balance"}, str(x)) {
					return nil, fmt.Errorf("proxy-groups[%d] 组类型无效", i)
				}
			case "proxies", "use":
				vals, ok := stringList(x)
				if !ok {
					return nil, fmt.Errorf("proxy-groups[%d] 成员列表无效", i)
				}
				x = vals
			case "url":
				s, err := unmask(str(x), secrets)
				if err != nil {
					return nil, err
				}
				if s != "" {
					u, err := url.Parse(s)
					if err != nil || u.Host == "" || (u.Scheme != "http" && u.Scheme != "https") {
						return nil, fmt.Errorf("proxy-groups[%d] 测速 URL 无效", i)
					}
				}
				x = s
			case "interval", "tolerance":
				n, ok := x.(float64)
				if !ok || n < 0 || n > 2147483647 || n != float64(int(n)) {
					return nil, fmt.Errorf("proxy-groups[%d] %s 应为非负整数", i, key)
				}
				x = int(n)
			case "strategy":
				if !slices.Contains([]string{"round-robin", "consistent-hashing", "sticky-sessions", ""}, str(x)) {
					return nil, fmt.Errorf("proxy-groups[%d] 均衡策略无效", i)
				}
			case "lazy":
				if _, ok := x.(bool); !ok {
					return nil, fmt.Errorf("proxy-groups[%d] lazy 应为开关", i)
				}
			case "include-all", "include-all-proxies", "include-all-providers":
				if _, ok := x.(bool); !ok {
					return nil, fmt.Errorf("proxy-groups[%d] 自动来源设置应为开关", i)
				}
			case "filter", "exclude-filter":
				pattern, ok := x.(string)
				if !ok || len(pattern) > 2048 || strings.ContainsAny(pattern, "\n\r") {
					return nil, fmt.Errorf("proxy-groups[%d] 筛选表达式应为单行且不超过 2048 字节", i)
				}
				value, err := unmask(pattern, secrets)
				if err != nil {
					return nil, err
				}
				for _, part := range strings.Split(value, "\x60") {
					if _, err := regexp2.Compile(part, regexp2.None); err != nil {
						return nil, fmt.Errorf("proxy-groups[%d] %s 正则表达式无效", i, key)
					}
				}
				x = value
			default:
				return nil, fmt.Errorf("proxy-groups[%d] 包含不支持的设置", i)
			}
			patch[key] = x
		}
		result = append(result, patch)
	}
	return result, nil
}

func applyGroups(raw *config.RawConfig, value any) error {
	groups, ok := value.([]any)
	if !ok {
		return errors.New("proxy-groups 覆盖数据无效")
	}
	existing := map[string]map[string]any{}
	for _, item := range raw.ProxyGroup {
		existing[str(item["name"])] = item
	}
	raw.ProxyGroup = make([]map[string]any, 0, len(groups))
	renamed := map[string]string{}
	for i, v := range groups {
		patch, ok := v.(map[string]any)
		if !ok {
			return fmt.Errorf("proxy-groups[%d] 覆盖数据格式错误", i)
		}
		base, name := str(patch["originalName"]), str(patch["name"])
		group := map[string]any{}
		if base != "" {
			if existing[base] == nil {
				return fmt.Errorf("proxy-groups[%d] 订阅中已无原组，请还原覆盖后重试", i)
			}
			group = maps.Clone(existing[base])
			if base != name {
				renamed[base] = name
			}
		}
		for key, x := range patch {
			switch key {
			case "originalName":
			case "name", "type", "proxies", "use", "url", "interval", "strategy", "tolerance", "lazy", "include-all", "include-all-proxies", "include-all-providers", "filter", "exclude-filter":
				group[key] = x
			default:
				return fmt.Errorf("proxy-groups[%d] 无法识别覆盖字段", i)
			}
		}
		if name == "" || str(group["type"]) == "" {
			return fmt.Errorf("proxy-groups[%d] 缺少名称或类型", i)
		}
		raw.ProxyGroup = append(raw.ProxyGroup, group)
	}
	if len(renamed) > 0 {
		for _, g := range raw.ProxyGroup {
			if names, ok := stringList(g["proxies"]); ok {
				names = slices.Clone(names)
				for i, name := range names {
					if newName, ok := renamed[name]; ok {
						names[i] = newName
					}
				}
				g["proxies"] = names
			}
		}
		for _, p := range raw.Proxy {
			if name, ok := renamed[str(p["dialer-proxy"])]; ok {
				p["dialer-proxy"] = name
			}
		}
		for _, providers := range []map[string]map[string]any{raw.ProxyProvider, raw.RuleProvider} {
			for _, p := range providers {
				if name, ok := renamed[str(p["proxy"])]; ok {
					p["proxy"] = name
				}
			}
		}
		renameRuleTargets(raw.Rule, renamed)
		for _, rules := range raw.SubRules {
			renameRuleTargets(rules, renamed)
		}
	}
	return nil
}

// Only change the policy column. Regex and logical payloads can contain commas;
// the SUB-RULE target names a sub-rule rather than an outbound group.
func renameRuleTargets(rules []string, renamed map[string]string) {
	for i, line := range rules {
		tp, _, target, params := RC.ParseRulePayload(line, true)
		name, ok := renamed[target]
		if !ok || tp == "SUB-RULE" {
			continue
		}
		parts := strings.Split(line, ",")
		column := len(parts) - 1 - len(params)
		if tp == "MATCH" {
			column = 1
		}
		if column >= 0 && column < len(parts) {
			parts[column] = name
			rules[i] = strings.Join(parts, ",")
		}
	}
}
