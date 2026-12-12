package engine

import (
	"errors"
	"fmt"
	"regexp"
	"strings"

	RC "github.com/metacubex/mihomo/rules/common"
)

// Exact PRIVATE set from FlClash v0.9.5 assets/data/GEOIP.dat. LAN is not
// equivalent: it omits CGNAT, documentation, benchmarking and reserved blocks.
const privatePrefixes = "0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.0.2.0/24 192.88.99.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/3 ::/127 fc00::/7 fe80::/10 ff00::/8"

// One OR at the original index preserves rule order, target, source selection
// and no-resolve. Only compiled rules change. The editor displays the original.
func compilePrivateRules(rules []string) {
	for i, line := range rules {
		if !strings.Contains(strings.ToLower(line), "geoip") {
			continue
		}
		kind, code, target, params := RC.ParseRulePayload(line, true)
		if (kind != "GEOIP" && kind != "SRC-GEOIP") || !strings.EqualFold(code, "private") || target == "" {
			continue
		}
		src, noResolve := RC.ParseParams(params)
		ip, suffix := "IP-CIDR", ""
		if kind == "SRC-GEOIP" || src {
			ip = "SRC-IP-CIDR"
		} else if noResolve {
			suffix = ",no-resolve"
		}
		var ranges []string
		for _, prefix := range strings.Fields(privatePrefixes) {
			ranges = append(ranges, "("+ip+","+prefix+suffix+")")
		}
		rules[i] = "OR,(" + strings.Join(ranges, ",") + ")," + target
	}
}

// Never send full parser errors: provider URLs, node credentials and rule text
// can all appear in them. Keep the section and its zero-based index.
var profileSection = regexp.MustCompile(`^(rules|proxy group|proxy|listener)(?:\[| )([0-9]+)`)

func profileParseError(err error) error {
	msg := err.Error()
	low := strings.ToLower(msg)
	where := ""
	if m := profileSection.FindStringSubmatch(low); m != nil {
		section := map[string]string{"rules": "rules", "proxy group": "proxy-groups", "proxy": "proxies", "listener": "listeners"}[m[1]]
		where = fmt.Sprintf("%s[%s] ", section, m[2])
	}
	switch {
	case strings.Contains(low, "can't download"), strings.Contains(low, "can't remove invalid"):
		return fmt.Errorf("%s本地 GeoIP、GeoSite 或 ASN 数据缺失或损坏，请修复安装包数据", where)
	case strings.Contains(low, "geosite"), strings.Contains(low, "geoip"):
		return fmt.Errorf("%s请核对地理分类名称与本地数据版本", where)
	case strings.HasPrefix(low, "proxy ") && strings.Contains(low, "duplicate"):
		return errors.New("代理节点或代理组名称重复")
	case strings.Contains(low, "loop"), strings.Contains(low, "circular"):
		return errors.New("proxy-groups 存在循环引用，请检查组成员")
	case strings.Contains(low, "provider"):
		return fmt.Errorf("%s请检查提供器的引用、来源或格式", where)
	case strings.HasPrefix(low, "rules["), strings.HasPrefix(low, "sub-rules"):
		if strings.Contains(low, "not found") {
			return fmt.Errorf("%s引用的策略、子规则或规则集不存在", where)
		}
		return fmt.Errorf("%s请检查规则类型、参数和目标策略", where)
	case strings.HasPrefix(low, "proxy group"):
		return fmt.Errorf("%s请检查组类型、成员和提供器引用", where)
	case strings.HasPrefix(low, "proxy "):
		return fmt.Errorf("%s节点类型或参数无效", where)
	case strings.Contains(low, "nameserver"), strings.Contains(low, "dns"), strings.Contains(low, "fake-ip"):
		return errors.New("dns.nameserver 配置无效，请检查解析服务器、备用 DNS 和增强模式")
	}
	return errors.New("分流配置校验失败，请检查代理组、规则、节点及 DNS")
}
