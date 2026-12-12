package engine

import (
	"errors"
	"net/netip"
	"strings"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

type routeSample struct {
	ID   uint64
	Flow string
}

// Only the inserted first rule is simulated. Never trigger a second request,
// an address lookup, or a new process lookup while editing a recording.
func (e *Engine) simulate(cfg *config.Config, s routeSample) (map[string]string, error) {
	var row Route
	for _, r := range e.history.list(3000) {
		if r.ID == s.ID && r.Flow == s.Flow {
			row = r
			break
		}
	}
	if row.ID == 0 {
		return nil, errors.New("这条连接记录已过期，请重新选择")
	}
	if len(cfg.Rules) == 0 {
		return nil, errors.New("请插入首条分流规则")
	}
	rule := cfg.Rules[0]
	if rule.RuleType() != C.Domain && rule.RuleType() != C.ProcessName {
		return nil, errors.New("仅支持模拟首条域名或应用分流规则")
	}
	md := &C.Metadata{Process: row.Process, NetWork: C.TCP}
	if err := md.SetRemoteAddress(row.Target); err != nil {
		return nil, errors.New("没有可回放的目标地址")
	}
	if row.IP != "" {
		md.DstIP, _ = netip.ParseAddr(row.IP)
	}
	if row.Host != "" {
		md.Host = strings.ToLower(row.Host)
	}
	if row.Protocol == "udp" {
		md.NetWork = C.UDP
	}
	hit, policy := rule.Match(md, C.RuleMatchHelper{})
	if !hit {
		return nil, errors.New("该规则没有命中记录中的应用或目标，可能发生过地址改写")
	}
	note := "首条规则命中。策略组最终节点由新连接建立时的选择和可用性决定。"
	result := policy
	switch cfg.General.Mode {
	case tunnel.Direct:
		result = "DIRECT"
	case tunnel.Global:
		result = "GLOBAL"
	}
	if cfg.General.Mode != tunnel.Rule {
		note = "当前模式会跳过规则列表。切换到规则模式后才会使用 " + policy + "。"
	}
	return map[string]string{"result": result, "note": note}, nil
}
