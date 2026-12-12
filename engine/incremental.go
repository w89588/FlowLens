package engine

import (
	"errors"
	"fmt"
	"maps"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/metacubex/mihomo/config"
	RC "github.com/metacubex/mihomo/rules/common"
)

type downloadedProfile struct {
	YAML  string
	Usage *SubscriptionUsage
}

// Missing counters must remain distinguishable from a measured zero.
type SubscriptionUsage struct {
	Upload   *int64 `json:"upload,omitempty"`
	Download *int64 `json:"download,omitempty"`
	Total    *int64 `json:"total,omitempty"`
	Expire   *int64 `json:"expire,omitempty"`
	Checked  int64  `json:"checked"`
}

func parseUsage(headers []string, now time.Time) *SubscriptionUsage {
	var u SubscriptionUsage
	for _, header := range headers {
		for _, item := range strings.Split(header, ";") {
			key, value, ok := strings.Cut(item, "=")
			n, err := strconv.ParseInt(strings.TrimSpace(value), 10, 64)
			if !ok || err != nil || n < 0 {
				continue
			}
			switch strings.ToLower(strings.TrimSpace(key)) {
			case "upload":
				u.Upload = &n
			case "download":
				u.Download = &n
			case "total":
				if n > 0 {
					u.Total = &n
				}
			case "expire":
				if n > 0 && n <= 253402300799 {
					u.Expire = &n
				}
			}
		}
	}
	if u == (SubscriptionUsage{}) {
		return nil
	}
	u.Checked = now.UnixMilli()
	return &u
}

func sameRouting(a, b Profile) bool {
	a.Usage, b.Usage = nil, nil
	a.FetchedAt, b.FetchedAt = 0, 0
	return sameValue(a, b)
}

// Work on an immutable copy. On any conflict the library retains the previous
// download, its edits and its working tunnel, including on automatic refresh.
func (p *Profile) updateSubscription(dl downloadedProfile) error {
	if p.Follow && p.YAML != "" && p.YAML != dl.YAML && len(p.Overrides) > 0 {
		base, err := rawProfile(Profile{YAML: p.YAML})
		if err != nil {
			return err
		}
		next, err := rawProfile(Profile{YAML: dl.YAML})
		if err != nil {
			return err
		}
		patch := maps.Clone(p.Overrides)
		renamed := map[string]string{}
		if v, ok := patch["proxy-groups"]; ok {
			patch["proxy-groups"], err = mergeUpdatedGroups(base, next, v, renamed)
			if err != nil {
				return err
			}
		}
		if rules, ok := stringList(patch["rules"]); ok {
			renameRuleTargets(base.Rule, renamed)
			renameRuleTargets(next.Rule, renamed)
			local := slices.Clone(rules)
			// Local rows use final group names. Only migrate stale references.
			missing := maps.Clone(renamed)
			for _, v := range renamed {
				delete(missing, v)
			}
			renameRuleTargets(local, missing)
			patch["rules"] = mergeLines(base.Rule, local, next.Rule, ruleIdentity)
		}
		if dns, ok := patch["dns"].(map[string]any); ok {
			if rows, ok := dns["nameserver-policy"].([]any); ok {
				plain := func(s []string) []string { return s }
				dns = maps.Clone(dns)
				dns["nameserver-policy"] = mergeDNSRows(dnsPolicyView(base.DNS, plain), rows, dnsPolicyView(next.DNS, plain))
				patch["dns"] = dns
			}
		}
		p.Overrides = patch
	}
	p.YAML, p.Usage, p.FetchedAt = dl.YAML, dl.Usage, time.Now().UnixMilli()
	return nil
}

func ruleIdentity(line string) string {
	kind, payload, _, params := RC.ParseRulePayload(line, true)
	if kind == "" {
		return line
	}
	return kind + "\x00" + payload + "\x00" + strings.Join(params, "\x00")
}

type itemID struct {
	key        string
	occurrence int
}

// Compare by occurrence so duplicate predicates never collapse. Unedited
// entries track source changes. Local deletions and local target changes win.
// When the user did not reorder entries, preserve the new source order.
func mergeLines(base, local, next []string, key func(string) string) []string {
	if slices.Equal(base, local) {
		return slices.Clone(next)
	}
	if slices.Equal(base, next) {
		return slices.Clone(local)
	}
	index := func(lines []string) ([]itemID, map[itemID]string) {
		seen := map[string]int{}
		ids := make([]itemID, 0, len(lines))
		byID := make(map[itemID]string, len(lines))
		for _, line := range lines {
			name := key(line)
			seen[name]++
			id := itemID{name, seen[name]}
			ids = append(ids, id)
			byID[id] = line
		}
		return ids, byID
	}
	b, old := index(base)
	l, ours := index(local)
	n, theirs := index(next)
	keep := make(map[itemID]string, len(n))
	var original, edited []itemID
	for _, id := range b {
		if _, ok := ours[id]; ok {
			original = append(original, id)
		}
	}
	for _, id := range l {
		prior, existed := old[id]
		if existed {
			edited = append(edited, id)
		}
		if !existed || prior != ours[id] {
			keep[id] = ours[id]
		} else if value, ok := theirs[id]; ok {
			keep[id] = value
		}
	}
	for _, id := range n {
		if _, was := old[id]; !was {
			if _, added := ours[id]; !added {
				keep[id] = theirs[id]
			}
		}
	}
	// A locally added predicate may later appear in the subscription. Keep
	// the local position and target, even when the remote copy moved down.
	n = slices.DeleteFunc(n, func(id itemID) bool {
		_, was := old[id]
		_, added := ours[id]
		return !was && added
	})
	main, extra := n, l
	reordered := !slices.Equal(original, edited)
	if reordered {
		main, extra = l, n
	}
	// Place insertions immediately after the preceding shared entry. A local
	// prefix stays ahead even when a subscription adds its own new prefix.
	shared := map[itemID]bool{}
	for _, id := range main {
		if _, ok := keep[id]; ok {
			shared[id] = true
		}
	}
	var anchor itemID
	after := map[itemID][]itemID{}
	for _, id := range extra {
		if _, ok := keep[id]; !ok {
			continue
		}
		if shared[id] {
			anchor = id
		} else {
			after[anchor] = append(after[anchor], id)
		}
	}
	out := make([]string, 0, len(keep))
	emit := func(id itemID) {
		for _, k := range after[id] {
			out = append(out, keep[k])
		}
	}
	// If the user reordered common entries, anchor upstream additions
	// after the local prefix instead of putting them ahead of it.
	if reordered {
		for len(main) > 0 {
			id := main[0]
			if _, exists := old[id]; exists {
				break
			}
			out = append(out, keep[id])
			main = main[1:]
		}
	}
	emit(itemID{})
	for _, id := range main {
		if value, ok := keep[id]; ok {
			out = append(out, value)
			emit(id)
		}
	}
	return out
}

func unchanged(s string) string { return s }

func mergeUpdatedGroups(base, next *config.RawConfig, value any, renamed map[string]string) ([]any, error) {
	list, ok := value.([]any)
	if !ok {
		return nil, errors.New("策略组覆盖格式错误")
	}
	old, fresh := map[string]map[string]any{}, map[string]map[string]any{}
	var b, l, n []string
	for _, g := range base.ProxyGroup {
		name := str(g["name"])
		old[name] = g
		b = append(b, name)
	}
	for _, g := range next.ProxyGroup {
		name := str(g["name"])
		fresh[name] = g
		n = append(n, name)
	}
	patches := map[string]map[string]any{}
	for k, v := range groupRenames(list, false) {
		renamed[k] = v
	}
	for i, v := range list {
		row, _ := v.(map[string]any)
		name, origin := str(row["name"]), str(row["originalName"])
		if name == "" || (name != origin && fresh[name] != nil && old[name] == nil) {
			return nil, fmt.Errorf("第 %d 个本地策略组与订阅新增组重名，请先改名", i+1)
		}
		id := origin
		if origin == "" {
			id = "\x00" + name
		} else if fresh[origin] == nil {
			if name != origin || len(row) > 2 {
				return nil, fmt.Errorf("订阅已移除本地修改过的第 %d 个策略组，请先调整或恢复来源设置", i+1)
			}
			continue
		} else if name != origin {
			renamed[origin] = name
		}
		l = append(l, id)
		patch := maps.Clone(row)
		if origin != "" {
			for _, k := range []string{"proxies", "use"} {
				if members, ok := stringList(row[k]); ok {
					was, _ := stringList(old[origin][k])
					now, _ := stringList(fresh[origin][k])
					if k == "proxies" {
						was = renamedMembers(was, renamed)
						now = renamedMembers(now, renamed)
					}
					patch[k] = mergeLines(was, members, now, unchanged)
				}
			}
		}
		patches[id] = patch
	}
	out := []any{}
	for _, id := range mergeLines(b, l, n, unchanged) {
		row := patches[id]
		if row == nil {
			row = map[string]any{"originalName": id, "name": id}
		}
		out = append(out, row)
	}
	return out, nil
}

func mergeDNSRows(base, local, next []any) []any {
	// Intern the server lists so secret-bearing resolver URLs never appear in
	// a diagnostic or an error string.
	values := map[string]any{}
	refs := map[string]string{}
	intern := func(rows []any) []string {
		result := make([]string, 0, len(rows))
		for _, v := range rows {
			row, _ := v.(map[string]any)
			name := strings.ToLower(str(row["domain"]))
			ref := refs[name]
			if ref == "" || !sameValue(values[ref], row) {
				ref = name + "\x00" + strconv.Itoa(len(values))
				refs[name], values[ref] = ref, row
			}
			result = append(result, ref)
		}
		return result
	}
	b, l, n := intern(base), intern(local), intern(next)
	result := []any{}
	for _, ref := range mergeLines(b, l, n, func(s string) string { name, _, _ := strings.Cut(s, "\x00"); return name }) {
		result = append(result, values[ref])
	}
	return result
}
