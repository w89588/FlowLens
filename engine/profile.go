package engine

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/metacubex/mihomo/component/process"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel"
	"go.yaml.in/yaml/v3"
)

const DefaultProfile = "mode: rule\nproxies: []\nproxy-groups: []\nrules:\n  - MATCH,DIRECT\n"

type Profile struct {
	FetchedAt  int64             `json:"fetchedAt,omitempty"`
	YAML       string            `json:"yaml"`
	URL        string            `json:"url"`
	Auto       bool              `json:"auto"`
	Selections map[string]string `json:"selections,omitempty"`
	// Keep the imported subscription byte-for-byte; visual edits are applied
	// separately to each download of the same subscription.
	Follow    bool               `json:"follow,omitempty"`
	Usage     *SubscriptionUsage `json:"usage,omitempty"`
	Overrides map[string]any     `json:"overrides,omitempty"`
}

func parseProfile(text string) (*config.Config, error) {
	return compileProfile(Profile{YAML: text})
}

func rawProfile(p Profile) (*config.RawConfig, error) {
	text := p.YAML
	if len(text) > 12<<20 || strings.TrimSpace(text) == "" {
		return nil, errors.New("配置为空或超过 12 MiB")
	}
	// Decode just the supported fields, directly into Mihomo's native types.
	// Round-tripping through a map would sort DNS policies and lose precedence.
	raw := config.DefaultRawConfig()
	var input struct {
		Mode          tunnel.TunnelMode         `yaml:"mode"`
		IPv6          bool                      `yaml:"ipv6"`
		GeodataMode   bool                      `yaml:"geodata-mode"`
		UnifiedDelay  bool                      `yaml:"unified-delay"`
		TCPConcurrent bool                      `yaml:"tcp-concurrent"`
		ProxyProvider map[string]map[string]any `yaml:"proxy-providers"`
		RuleProvider  map[string]map[string]any `yaml:"rule-providers"`
		Proxy         []map[string]any          `yaml:"proxies"`
		ProxyGroup    []map[string]any          `yaml:"proxy-groups"`
		Rule          []string                  `yaml:"rules"`
		SubRules      map[string][]string       `yaml:"sub-rules"`
		Hosts         map[string]any            `yaml:"hosts"`
		DNS           config.RawDNS             `yaml:"dns"`
	}
	input.Mode, input.IPv6, input.DNS = raw.Mode, raw.IPv6, raw.DNS
	if err := yaml.Unmarshal([]byte(text), &input); err != nil {
		return nil, errors.New("YAML 格式或字段类型错误，请检查分流模式、缩进及重复字段")
	}
	if input.Proxy == nil && input.ProxyProvider == nil && input.Rule == nil {
		return nil, errors.New("需要 Clash YAML，缺少节点或规则")
	}
	raw.Mode, raw.IPv6, raw.DNS = input.Mode, input.IPv6, input.DNS
	raw.GeodataMode, raw.UnifiedDelay, raw.TCPConcurrent = input.GeodataMode, input.UnifiedDelay, input.TCPConcurrent
	raw.Proxy, raw.ProxyGroup, raw.ProxyProvider = input.Proxy, input.ProxyGroup, input.ProxyProvider
	raw.Rule, raw.SubRules, raw.RuleProvider, raw.Hosts = input.Rule, input.SubRules, input.RuleProvider, input.Hosts
	raw.DNS.Listen, raw.DNS.ListenRoutingMark = "", 0
	raw.FindProcessMode, raw.LogLevel = process.FindProcessAlways, log.WARNING
	raw.Sniffer.Enable, raw.Sniffer.ParsePureIp, raw.Sniffer.OverrideDest = true, true, false
	raw.Sniffer.Sniff = map[string]config.RawSniffingConfig{
		"HTTP": {Ports: []string{"80", "8080-8880"}}, "TLS": {Ports: []string{"443", "8443"}},
	}
	// Missing or damaged datasets must never trigger an implicit remote download
	// from a profile validation request. FlowLens provisions the packaged files.
	raw.GeoXUrl = config.RawGeoXUrl{}
	if err := applyOverrides(raw, p.Overrides); err != nil {
		return nil, err
	}
	return raw, nil
}

func compileProfile(p Profile) (_ *config.Config, err error) {
	return compileScopedProfile(p, "preview")
}

func compileScopedProfile(p Profile, id string) (_ *config.Config, err error) {
	// Mihomo's parser also updates the UI name list on the way to validating
	// rules. Keep the active list intact until the whole profile is accepted.
	prev := config.GetProxyNameList()
	defer func() {
		if recover() != nil {
			err = errors.New("内核无法解析配置，请检查代理组及正则表达式")
		}
		if err != nil {
			config.SetProxyNameList(prev)
		}
	}()
	raw, err := rawProfile(p)
	if err != nil {
		return nil, err
	}
	compilePrivateRules(raw.Rule)
	for _, rules := range raw.SubRules {
		compilePrivateRules(rules)
	}
	if err = scopeProviderPaths(raw, id); err != nil {
		return nil, err
	}
	// ParseRawConfig temporarily applies General settings globally. Preserve
	// the live routing mode even while an uncommitted candidate is checked.
	mode := raw.Mode
	raw.Mode = tunnel.Mode()
	cfg, err := config.ParseRawConfig(raw)
	if err != nil {
		return nil, profileParseError(err)
	}
	cfg.General.Mode = mode
	if err = checkProviders(cfg); err != nil {
		return nil, err
	}
	if err = validateGroupMembers(cfg, raw, false); err != nil {
		return nil, err
	}
	if err = prependApplicationRules(cfg, raw, p); err != nil {
		return nil, err
	}
	return cfg, nil
}
func (e *Engine) apply(p Profile, persist bool) error {
	return e.applyLibrary(p, persist, nil)
}

// Validate before changing either the saved library or the active tunnel.
func (e *Engine) applyLibrary(p Profile, persist bool, library *profileLibrary) error {
	if e.trial != nil {
		return errTrialActive
	}
	previous := config.GetProxyNameList()
	id := e.library.Active
	if library != nil {
		id = library.Active
	}
	cfg, err := compileScopedProfile(p, id)
	if err != nil {
		if e.liveConfig == nil {
			e.warning = "配置无法加载，网络入口保持关闭"
			tunnel.OnSuspend()
		}
		return err
	}
	// External sources initialize only during application. Reject an empty
	// provider before committing a replacement, then restore the old tunnel.
	prior, priorRules := e.liveConfig, e.ruleStats
	dynamic := hasManagedProviders(cfg)
	if dynamic {
		if err = e.activateProfile(cfg, p, false); err != nil {
			e.restoreProfile(prior, priorRules, e.profile, previous)
			return err
		}
	}
	if persist {
		if library == nil {
			err = e.save(p)
		} else {
			err = e.saveLibrary(p, *library)
		}
		if err != nil {
			if dynamic {
				e.restoreProfile(prior, priorRules, e.profile, previous)
			} else {
				config.SetProxyNameList(previous)
			}
			return errors.New("无法保存分流配置，请检查磁盘空间与目录权限")
		}
	}
	if !dynamic {
		// The remaining configuration is fully checked during compilation.
		if err := e.activateProfile(cfg, p, false); err != nil {
			return err
		}
	}
	closeProviders(prior)
	e.profile = p
	e.reconcileAppScope()
	return nil
}

func (e *Engine) activateProfile(cfg *config.Config, p Profile, reuse bool) error {
	e.smartReset()
	e.health.resetNodeHistory()
	e.dashboard.catalog = nil
	if !reuse {
		e.bindRuleLabels(cfg, p)
	}
	e.liveConfig = cfg
	var validate func() error
	if hasManagedProviders(cfg) {
		validate = func() error { return providerLoadError(cfg, p) }
	}
	if err := executor.ApplyConfigChecked(cfg, true, reuse, validate); err != nil {
		e.warning = "提供器不可用，网络入口保持关闭"
		return err
	}
	e.warning = ""
	for k, v := range p.Selections {
		_ = choose(k, v)
	}
	return nil
}
func (e *Engine) save(p Profile) error {
	l := e.copyLibrary()
	entry := l.find(l.Active)
	if p.URL != e.profile.URL || p.Auto != e.profile.Auto || p.FetchedAt != e.profile.FetchedAt {
		entry.Schedule = subscriptionSchedule{}
	}
	if !sameRouting(e.profile, p) {
		reason := "修改配置"
		if e.profile.URL != "" && p.URL == e.profile.URL && p.YAML != e.profile.YAML {
			reason = "更新订阅"
		}
		entry.remember(e.profile, reason)
		if p.URL != "" || p.YAML != e.profile.YAML {
			entry.Sources = nil
		}
	}
	return e.saveLibrary(p, l)
}
func (e *Engine) refresh(ctx context.Context, p Profile, revision string) error {
	e.mu.Lock()
	if e.trial != nil {
		e.mu.Unlock()
		return errTrialActive
	}
	start := e.copyLibrary().Revision
	e.mu.Unlock()
	if revision != "" && start != revision {
		return staleLibrary
	}
	download, err := e.fetchSubscription(ctx, p.URL)
	if err != nil {
		return err
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.library.Revision != start {
		return errors.New("下载期间配置已变更，请重新刷新")
	}
	if p.URL == e.profile.URL {
		auto := p.Auto
		p = e.profile
		p.Auto = auto
	} else {
		p = Profile{URL: p.URL, Auto: p.Auto, Follow: true}
	}
	if err = p.updateSubscription(download); err != nil {
		return err
	}
	if sameRouting(e.profile, p) {
		if err = e.save(p); err != nil {
			return err
		}
		e.profile = p
		return nil
	}
	return e.apply(p, true)
}

func (e *Engine) fetchSubscription(ctx context.Context, endpoint string) (downloadedProfile, error) {
	u, err := url.Parse(endpoint)
	if err != nil || u.Scheme != "https" || u.Host == "" || u.User != nil {
		return downloadedProfile{}, errors.New("只接受 HTTPS 订阅地址")
	}
	ctx, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, "GET", endpoint, nil)
	if err != nil {
		return downloadedProfile{}, errors.New("订阅地址无效")
	}
	req.Header.Set("User-Agent", "Clash.Meta/FlowLens")
	t := &http.Transport{DialContext: e.maintenanceDial}
	defer t.CloseIdleConnections()
	client := &http.Client{Transport: t, CheckRedirect: func(r *http.Request, via []*http.Request) error {
		if len(via) >= 5 || r.URL.Scheme != "https" || r.URL.User != nil {
			return errors.New("不安全的跳转")
		}
		return nil
	}}
	resp, err := client.Do(req)
	if err != nil {
		return downloadedProfile{}, subscriptionError{}
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return downloadedProfile{}, subscriptionError{code: resp.StatusCode, after: retryAfter(resp.Header.Get("Retry-After"), time.Now())}
	}
	b, err := io.ReadAll(io.LimitReader(resp.Body, 12<<20+1))
	if err != nil {
		return downloadedProfile{}, subscriptionError{}
	}
	if len(b) > 12<<20 {
		return downloadedProfile{}, errors.New("订阅内容超过 12 MiB")
	}
	if _, ok := shareContent(string(b)); ok {
		b, err = subscriptionNodesYAML(b)
		if err != nil {
			return downloadedProfile{}, err
		}
	}
	return downloadedProfile{YAML: string(b), Usage: parseUsage(resp.Header.Values("Subscription-Userinfo"), time.Now())}, nil
}

func choose(group, name string) error {
	p, ok := tunnel.AllProxies()[group]
	if !ok {
		return errors.New("代理组不存在")
	}
	sel, ok := p.Adapter().(interface{ Set(string) error })
	if !ok {
		return errors.New("该组由自动策略选择")
	}
	return sel.Set(name)
}
func nodes(revision string) map[string]any {
	out := map[string]any{}
	for n, p := range tunnel.AllProxies() {
		item := map[string]any{"type": p.Type().String()}
		if g, ok := p.Adapter().(interface {
			Now() string
			Proxies() []C.Proxy
		}); ok {
			all := []string{}
			for _, a := range g.Proxies() {
				all = append(all, a.Name())
			}
			item["all"] = all
			item["revision"] = revision
			item["now"] = g.Now()
		}
		out[n] = item
	}
	return out
}
func speed(ctx context.Context, name string) (uint16, error) {
	p, ok := tunnel.AllProxies()[name]
	if !ok {
		return 0, errors.New("节点不存在")
	}
	ctx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	return p.URLTest(ctx, "https://www.gstatic.com/generate_204", nil)
}
