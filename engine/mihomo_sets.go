package engine

import (
	"errors"
	"fmt"
	"net/netip"
	"net/url"
	"slices"
	"strconv"
	"strings"

	"github.com/metacubex/mihomo/component/trie"
	"github.com/metacubex/mihomo/config"
)

const localSets = "rule-providers"

// Local rule sources are additions. Refreshing a subscription replaces its
// own sources independently, without disclosing their URLs or request headers.
func ruleSetView(v any) ([]any, map[string]bool) {
	rows, _ := v.([]any)
	out := make([]any, 0, len(rows))
	names := map[string]bool{}
	for _, row := range rows {
		x, _ := row.(map[string]any)
		name := str(x["name"])
		names[name] = true
		item := map[string]any{"name": name, "originalName": name, "type": x["type"], "behavior": x["behavior"]}
		if item["type"] == "inline" {
			item["payload"] = x["payload"]
			if x["market"] != nil {
				item["market"] = x["market"]
			}
		} else {
			item["format"] = x["format"]
			item["interval"] = x["interval"]
		}
		out = append(out, item)
	}
	return out, names
}

func editSets(previous, v any) ([]any, error) {
	input, ok := v.([]any)
	if !ok || len(input) > 512 {
		return nil, errors.New("本地规则集最多 512 个")
	}
	old := map[string]string{}
	existing, _ := previous.([]any)
	for _, item := range existing {
		x, _ := item.(map[string]any)
		old[str(x["name"])] = str(x["url"])
	}
	result := make([]any, 0, len(input))
	seen := map[string]bool{}
	for i, row := range input {
		x, _ := row.(map[string]any)
		name := strings.TrimSpace(str(x["name"]))
		kind, behavior := str(x["type"]), str(x["behavior"])
		if seen[name] || name == "" || strings.ContainsAny(name, ",\r\n") || !slices.Contains([]string{"domain", "ipcidr", "classical"}, behavior) {
			return nil, fmt.Errorf("规则集[%d] 名称重复、为空或分类错误", i)
		}
		seen[name] = true
		set := map[string]any{"name": name, "type": kind, "behavior": behavior}
		switch kind {
		case "inline":
			if x["market"] != nil {
				entry, ok := marketItem(str(x["market"]))
				if !ok || entry.behavior != behavior {
					return nil, fmt.Errorf("规则集[%d] 市场来源无效", i)
				}
				set["market"] = entry.id
			}
			payload, ok := stringList(x["payload"])
			if !ok || len(payload) == 0 || len(payload) > 20000 {
				return nil, fmt.Errorf("规则集[%d] 请输入 1 至 20000 条规则", i)
			}
			var tree trie.DomainSetBuilder
			for j, line := range payload {
				valid := line != "" && !strings.ContainsAny(line, "\r\n@?#&") && !strings.Contains(line, "://")
				switch behavior {
				case "domain":
					valid = valid && !strings.ContainsAny(line, " /,") && tree.Insert(line) == nil
				case "ipcidr":
					_, err := netip.ParsePrefix(line)
					valid = valid && err == nil
				case "classical":
					k, value, ok := strings.Cut(line, ",")
					valid = valid && ok && value != "" && !strings.Contains(value, ",") && slices.Contains([]string{"DOMAIN", "DOMAIN-SUFFIX", "DOMAIN-KEYWORD", "PROCESS-NAME", "IP-CIDR", "IP-CIDR6", "DST-PORT"}, k)
					if k == "IP-CIDR" || k == "IP-CIDR6" {
						_, err := netip.ParsePrefix(value)
						valid = valid && err == nil
					}
					if k == "DST-PORT" {
						n, err := strconv.Atoi(value)
						valid = valid && err == nil && n > 0 && n <= 65535
					}
				}
				if !valid {
					return nil, fmt.Errorf("规则集[%d] 第 %d 条格式错误，行内无需目标策略", i, j+1)
				}
			}
			set["payload"] = payload
		case "http":
			address := str(x["url"])
			if address == "" && str(x["originalName"]) == name {
				address = old[name]
			}
			source, err := url.Parse(address)
			if err != nil || source.Scheme != "https" || source.Hostname() == "" || source.User != nil || source.Fragment != "" {
				return nil, fmt.Errorf("规则集[%d] 需要完整 HTTPS 地址", i)
			}
			format := str(x["format"])
			seconds, err := strconv.Atoi(fmt.Sprint(x["interval"]))
			if !slices.Contains([]string{"yaml", "text", "mrs"}, format) || (format == "mrs" && behavior == "classical") || err != nil || seconds < 3600 || seconds > 31536000 {
				return nil, fmt.Errorf("规则集[%d] 格式不匹配或更新间隔超出 1 小时至 365 天", i)
			}
			set["url"], set["format"], set["interval"] = address, format, seconds
		default:
			return nil, fmt.Errorf("规则集[%d] 来源类型无效", i)
		}
		result = append(result, set)
	}
	return result, nil
}

func appendRuleSets(raw *config.RawConfig, v any) error {
	rows, err := editSets(nil, v)
	if err != nil {
		return err
	}
	if raw.RuleProvider == nil {
		raw.RuleProvider = map[string]map[string]any{}
	}
	for i, row := range rows {
		x := row.(map[string]any)
		name := str(x["name"])
		if raw.RuleProvider[name] != nil {
			return fmt.Errorf("规则集[%d] 与配置来源中的规则集重名", i)
		}
		delete(x, "name")
		delete(x, "market")
		if str(x["type"]) == "http" {
			x["size-limit"] = 16 << 20
		}
		raw.RuleProvider[name] = x
	}
	return nil
}
