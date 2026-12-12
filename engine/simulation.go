package engine

import (
	"errors"
	"fmt"
	"net/netip"
	"slices"
	"strings"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/rules"
	RC "github.com/metacubex/mihomo/rules/common"
	"github.com/metacubex/mihomo/rules/logic"
	"github.com/metacubex/mihomo/tunnel"
	"golang.org/x/net/idna"
)

type routeSample struct {
	ID                               uint64
	Flow, Host, IP, Process, Network string
	Port                             uint16
	// Older clients only replayed an inserted first rule. Keep that guard
	// for edits. Trace permits arbitrary non-mutating queries.
	Trace       bool
	Application bool
}

func (e *Engine) sampleMetadata(s routeSample) (*C.Metadata, error) {
	md := &C.Metadata{NetWork: C.TCP}
	if s.ID != 0 {
		for _, r := range e.history.list(3000) {
			if r.ID != s.ID || r.Flow != s.Flow {
				continue
			}
			if err := md.SetRemoteAddress(r.Target); err != nil {
				return nil, errors.New("没有可回放的目标地址")
			}
			if src, err := netip.ParseAddrPort(r.Source); err == nil {
				md.SrcIP, md.SrcPort = src.Addr(), src.Port()
			}
			if r.IP != "" {
				md.DstIP, _ = netip.ParseAddr(r.IP)
			}
			if r.Host != "" {
				md.Host = strings.ToLower(r.Host)
			}
			if r.Protocol == "udp" {
				md.NetWork = C.UDP
			}
			md.Process = r.Process
			return md, nil
		}
		return nil, errors.New("这条连接记录已过期，请重新选择")
	}
	if !s.Trace || s.Flow != "" {
		return nil, errors.New("请提供有效连接记录")
	}
	md.DstPort = s.Port
	if md.DstPort == 0 {
		md.DstPort = 443
	}
	switch strings.ToLower(s.Network) {
	case "udp":
		md.NetWork = C.UDP
	case "tcp", "":
	default:
		return nil, errors.New("仅支持 TCP 或 UDP")
	}
	host := strings.TrimSpace(s.Host)
	if ip, err := netip.ParseAddr(host); err == nil {
		if s.IP != "" && s.IP != host {
			return nil, errors.New("目标 IP 与补充 IP 不一致")
		}
		s.IP = ip.String()
	} else if host != "" {
		name, err := idna.Lookup.ToASCII(strings.TrimSuffix(host, "."))
		if err != nil || !basicHost(name) {
			return nil, errors.New("请填写域名或 IP，不要包含协议、路径或端口")
		}
		md.Host = strings.ToLower(name)
	}
	if s.IP != "" {
		ip, err := netip.ParseAddr(s.IP)
		if err != nil || ip.Zone() != "" {
			return nil, errors.New("目标 IP 格式错误")
		}
		md.DstIP = ip.Unmap()
	}
	if md.Host == "" && !md.DstIP.IsValid() {
		return nil, errors.New("请填写目标域名或 IP")
	}
	if len(s.Process) > 512 || strings.ContainsAny(s.Process, "\x00\r\n") {
		return nil, errors.New("进程名无效")
	}
	md.Process = strings.TrimSpace(s.Process)
	return md, nil
}

// A missing field must be detected when its condition is reached, including
// inside NOT/AND/OR or a sub-rule. In particular, the zero value of Type is
// HTTP and would silently match an unknown inbound. Use Mihomo's own logic
// parser so short-circuit evaluation and PASS-RULE retain their semantics.
type sampleGuard struct {
	missing string
	loaded  map[string]bool
	sub     map[string][]C.Rule
}

type guardedCondition struct {
	C.Rule
	guard *sampleGuard
}

func (c guardedCondition) Match(md *C.Metadata, helper C.RuleMatchHelper) (bool, string) {
	g := c.guard
	if g.missing != "" {
		return false, ""
	}
	switch c.RuleType() {
	case C.RuleSet:
		for _, name := range c.ProviderNames() {
			if !g.loaded[name] {
				g.missing = "规则集未加载或草稿已更改"
				break
			}
		}
	case C.IPCIDR, C.GEOIP, C.IPASN, C.IPSuffix:
		if !md.DstIP.IsValid() {
			g.missing = "缺少目标 IP"
		}
	case C.ProcessPath, C.ProcessPathRegex, C.ProcessPathWildcard:
		g.missing = "缺少进程路径"
	case C.SrcIPCIDR, C.SrcGEOIP, C.SrcIPASN, C.SrcIPSuffix, C.SrcPort:
		if !md.SrcIP.IsValid() {
			g.missing = "缺少来源地址"
		}
	case C.InUser, C.InName, C.InPort, C.InType, C.Uid, C.DSCP, C.RematchName:
		g.missing = "缺少入站或系统信息"
	}
	if g.missing != "" {
		return false, ""
	}
	return c.Rule.Match(md, helper)
}

func (g *sampleGuard) parse(kind, payload, target string, params []string, _ map[string][]C.Rule) (C.Rule, error) {
	switch kind {
	case "AND":
		return logic.NewAND(payload, target, g.parse)
	case "OR":
		return logic.NewOR(payload, target, g.parse)
	case "NOT":
		return logic.NewNOT(payload, target, g.parse)
	case "SUB-RULE":
		return logic.NewSubRule(payload, target, g.sub, g.parse)
	}
	parsed, err := rules.ParseRule(kind, payload, target, params, nil)
	if err != nil {
		return nil, err
	}
	return guardedCondition{parsed, g}, nil
}

func (g *sampleGuard) wrap(rule C.Rule, line string) (C.Rule, error) {
	switch rule.RuleType() {
	case C.AND, C.OR, C.NOT, C.SubRules:
		lines := []string{line}
		compilePrivateRules(lines)
		kind, payload, target, params := RC.ParseRulePayload(lines[0], true)
		parsed, err := g.parse(kind, payload, target, params, nil)
		if err != nil {
			return nil, errors.New("无法离线解析复合条件")
		}
		return parsed, nil
	}
	return guardedCondition{rule, g}, nil
}

// Match the compiled candidate, never the live rule wrappers. No DNS, process
// lookup, dial or proxy test. Only an already loaded and unchanged rule set
// may participate, because Mihomo resolves rule providers via the live tunnel.
func (e *Engine) simulate(cfg *config.Config, s routeSample, raw, active *config.RawConfig) (result map[string]any, err error) {
	return e.simulateSelection(cfg, s, raw, active, e.profile.Selections)
}

func (e *Engine) simulateSelection(cfg *config.Config, s routeSample, raw, active *config.RawConfig, selected map[string]string) (result map[string]any, err error) {
	defer func() {
		if recover() != nil {
			result = nil
			err = errors.New("无法离线模拟该条件，请检查规则和目标")
		}
	}()
	md, err := e.sampleMetadata(s)
	if err != nil {
		return nil, err
	}
	for group, name := range selected {
		if g := cfg.Proxies[group]; g != nil {
			if set, ok := g.Adapter().(interface{ Set(string) error }); ok {
				_ = set.Set(name)
			}
		}
	}
	path := func(target string) ([]string, C.AdapterType, bool) {
		chain := []string{}
		var last C.AdapterType
		dynamic := false
		for a := cfg.Proxies[target]; a != nil && len(chain) < 32; a = a.Unwrap(md, false) {
			if slices.Contains(chain, a.Name()) {
				dynamic = true
				break
			}
			chain = append(chain, a.Name())
			last = a.Type()
			if last == C.URLTest || last == C.Fallback || last == C.LoadBalance {
				dynamic = true
			}
		}
		if len(chain) == 0 {
			chain = append(chain, target)
		}
		return chain, last, dynamic
	}
	steps := []map[string]any{}
	note := []string{}
	warn := func(msg string) {
		if !slices.Contains(note, msg) {
			note = append(note, msg)
		}
	}
	complete := true
	policy := "DIRECT"
	matched, tried := 0, 0
	prefix := len(cfg.Rules) - len(raw.Rule)
	if prefix < 0 {
		return nil, errors.New("内核规则与草稿不一致，请重新加载")
	}
	expected := prefix + 1
	if s.Application {
		expected = 1
	}
	if cfg.General.Mode != tunnel.Rule && s.Trace {
		warn("当前模式跳过规则列表。")
	} else {
		available := tunnel.RuleProviders()
		guard := &sampleGuard{loaded: map[string]bool{}, sub: map[string][]C.Rule{}}
		for name, def := range raw.RuleProvider {
			provider := available[name]
			guard.loaded[name] = provider != nil && provider.Count() > 0 && sameValue(def, active.RuleProvider[name])
		}
		for name, list := range cfg.SubRules {
			for i, rule := range list {
				wrapped, err := guard.wrap(rule, raw.SubRules[name][i])
				if err != nil {
					return nil, err
				}
				guard.sub[name] = append(guard.sub[name], wrapped)
			}
		}
		for i, rule := range cfg.Rules {
			tried = i + 1
			if !s.Trace && (i >= expected || rule.RuleType() != C.Domain && rule.RuleType() != C.ProcessName) {
				break
			}
			state := "未命中"
			guard.missing = ""
			line := ""
			if i >= prefix {
				line = raw.Rule[i-prefix]
			}
			condition, err := guard.wrap(rule, line)
			if err != nil {
				return nil, err
			}
			helper := C.RuleMatchHelper{
				ResolveIP: func() {
					if !md.DstIP.IsValid() {
						guard.missing = "缺少目标 IP"
					}
				},
				FindProcess: func() {
					if md.Process == "" {
						guard.missing = "缺少进程名"
					}
				},
				CheckPassRule: func(name string) bool { _, kind, _ := path(name); return kind == C.PassRule },
			}
			hit, target := condition.Match(md, helper)
			missing := guard.missing
			stop := false
			if missing != "" {
				state = missing
				complete = false
				warn(missing + "，模拟结果仅供参考。")
			} else if hit {
				_, kind, dynamic := path(target)
				a := cfg.Proxies[target]
				switch {
				case a == nil:
					state = "目标不可用"
				case kind == C.Pass:
					state = "PASS，继续匹配"
				case kind == C.Rematch:
					state = "需要运行时重新匹配"
					warn("重新匹配需要真实连接，模拟到此为止。")
					complete = false
					policy = target
					stop = true
				case md.NetWork == C.UDP && !a.SupportUDP():
					state = "出口不支持 UDP"
				default:
					if dynamic {
						warn("自动策略组会根据连接时的状态选择节点。")
					}
					policy, matched, state, stop = target, i+1, "命中", true
				}
			}
			if len(steps) < 40 || stop {
				steps = append(steps, map[string]any{"row": i + 1, "kind": rule.RuleType().String(), "state": state})
			}
			if stop || (!s.Trace && tried >= expected) {
				break
			}
		}
		if !s.Trace && matched > 0 && matched < expected {
			return nil, errors.New("此进程已有优先的应用分流，请先在应用分流页改为跟随规则")
		}
		if !s.Trace && matched != expected {
			return nil, errors.New("首条规则未命中记录中的应用或目标，请检查地址改写")
		}
		if matched == 0 && policy == "DIRECT" {
			warn("未命中可用规则，默认直连。")
		}
	}
	if cfg.General.Mode != tunnel.Rule {
		if !s.Trace {
			warn("当前模式跳过规则，需切换为规则模式才会使用 " + policy + "。")
		}
		policy = "DIRECT"
		if cfg.General.Mode == tunnel.Global {
			policy = "GLOBAL"
		}
	}
	chain, _, dyn := path(policy)
	for _, g := range raw.ProxyGroup {
		if !slices.Contains(chain, str(g["name"])) {
			continue
		}
		use, _ := stringList(g["use"])
		if len(use) > 0 || g["include-all"] == true || g["include-all-providers"] == true {
			complete = false
			warn("提供器节点以实际加载结果为准。")
		}
	}
	if dyn {
		warn("自动策略组会根据连接时的状态选择节点。")
	}
	if matched > 0 && cfg.General.Mode == tunnel.Rule {
		if matched <= prefix {
			note = append([]string{"优先命中应用分流。"}, note...)
		} else {
			note = append([]string{fmt.Sprintf("第 %d 条规则命中。", matched-prefix)}, note...)
		}
	}
	return map[string]any{"result": policy, "chain": chain, "matched": matched, "evaluated": tried, "applicationCount": prefix, "steps": steps, "complete": complete, "note": strings.Join(note, " ")}, nil
}
