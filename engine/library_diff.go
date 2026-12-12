package engine

import (
	"fmt"
	"strconv"
	"strings"
)

// Return semantic differences only. A replaced password or URL changes the
// corresponding row but no location, node name, URL, rule or password is sent.
func libraryDiff(current, old Profile) map[string]any {
	rows := []any{}
	add := func(label string, a, b any) {
		rows = append(rows, map[string]any{"field": label, "current": fmt.Sprint(a), "previous": fmt.Sprint(b)})
	}
	compare := func(label string, a, b any) {
		if !sameValue(a, b) {
			add(label, "已修改", "原设置")
		}
	}
	compare("订阅来源", current.URL, old.URL)
	if current.Auto != old.Auto {
		on := map[bool]string{true: "开启", false: "关闭"}
		add("自动更新", on[current.Auto], on[old.Auto])
	}
	if current.Follow != old.Follow {
		on := map[bool]string{true: "跟随订阅", false: "固定列表"}
		add("更新策略", on[current.Follow], on[old.Follow])
	}
	compare("应用分流与抓包名单", current.Overrides[appPolicies], old.Overrides[appPolicies])
	compare("已选出口", current.Selections, old.Selections)
	a, ea := rawProfile(current)
	b, eb := rawProfile(old)
	if ea == nil && eb == nil {
		if a.Mode != b.Mode {
			add("分流模式", a.Mode.String(), b.Mode.String())
		}
		for _, item := range []struct {
			label string
			a, b  bool
		}{
			{"IPv6", a.IPv6, b.IPv6}, {"统一延迟", a.UnifiedDelay, b.UnifiedDelay},
			{"TCP 并发", a.TCPConcurrent, b.TCPConcurrent}, {"地理数据库", a.GeodataMode, b.GeodataMode},
		} {
			if item.a != item.b {
				on := map[bool]string{true: "开启", false: "关闭"}
				add(item.label, on[item.a], on[item.b])
			}
		}
		byName := func(entries []map[string]any) map[string]map[string]any {
			m := map[string]map[string]any{}
			for _, v := range entries {
				m[str(v["name"])] = v
			}
			return m
		}
		counts := func(label string, now, then map[string]map[string]any) {
			if sameValue(now, then) {
				return
			}
			added, changed, removed := 0, 0, 0
			for k, v := range now {
				if before, found := then[k]; !found {
					added++
				} else if !sameValue(v, before) {
					changed++
				}
			}
			for k := range then {
				if _, ok := now[k]; !ok {
					removed++
				}
			}
			add(label, fmt.Sprintf("%d 项（+%d / −%d / 修改 %d）", len(now), added, removed, changed), fmt.Sprintf("%d 项", len(then)))
		}
		counts("节点", byName(a.Proxy), byName(b.Proxy))
		counts("策略组", byName(a.ProxyGroup), byName(b.ProxyGroup))
		counts("节点提供方", a.ProxyProvider, b.ProxyProvider)
		counts("规则提供方", a.RuleProvider, b.RuleProvider)
		if !sameValue(a.Rule, b.Rule) {
			first := 0
			for first < min(len(a.Rule), len(b.Rule)) && a.Rule[first] == b.Rule[first] {
				first++
			}
			add("分流规则", fmt.Sprintf("%d 条（从第 %d 条开始变化）", len(a.Rule), first+1), fmt.Sprintf("%d 条", len(b.Rule)))
		}
		compare("子规则", a.SubRules, b.SubRules)
		compare("DNS", a.DNS, b.DNS)
		compare("Hosts", a.Hosts, b.Hosts)
	}
	if current.YAML != old.YAML {
		lines := func(s string) string {
			return strconv.Itoa(strings.Count(strings.TrimSuffix(s, "\n"), "\n")+1) + " 行"
		}
		add("YAML 内容", lines(current.YAML), lines(old.YAML))
	}
	compare("本地覆盖", current.Overrides, old.Overrides)
	return map[string]any{"rows": rows}
}
