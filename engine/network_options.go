package engine

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"runtime"
	"strings"

	C "github.com/metacubex/mihomo/constant"
	LC "github.com/metacubex/mihomo/listener/config"
	"go4.org/netipx"
)

type TunPreferences struct {
	Stack     string   `json:"stack"`
	MTU       int      `json:"mtu"`
	DNSHijack bool     `json:"dnsHijack"`
	Strict    bool     `json:"strict"`
	Exclude   []string `json:"exclude"`
}

func defaultTunPrefs() TunPreferences {
	return tunDefaultsFor(mobileTunnel)
}

func tunDefaultsFor(android bool) TunPreferences {
	p := TunPreferences{Stack: "mixed", MTU: 1500, DNSHijack: !android, Exclude: []string{}}
	if android {
		p.Stack = "gvisor"
	}
	return p
}

func (p *TunPreferences) normalize() error {
	if p.MTU < 1280 || p.MTU > 9000 {
		return errors.New("MTU 请输入 1280 至 9000 之间的整数")
	}
	if p.Stack != "system" && p.Stack != "mixed" && p.Stack != "gvisor" {
		return errors.New("不支持的 TUN 协议栈")
	}
	if len(p.Exclude) > 64 {
		return errors.New("最多填写 64 个排除网段")
	}
	seen := map[netip.Prefix]bool{}
	prefixes := []string{}
	for _, value := range p.Exclude {
		prefix, err := netip.ParsePrefix(strings.TrimSpace(value))
		if err != nil || prefix.Addr().Is4In6() || prefix.Bits() == 0 {
			return errors.New("排除路由需使用 CIDR，例如 192.168.0.0/16，不允许排除默认路由")
		}
		prefix = prefix.Masked()
		if !seen[prefix] {
			prefixes = append(prefixes, prefix.String())
			seen[prefix] = true
		}
	}
	p.Exclude = prefixes
	_, err := p.routes()
	return err
}

func (p TunPreferences) routes() ([]string, error) {
	var builder netipx.IPSetBuilder
	builder.AddPrefix(netip.MustParsePrefix("0.0.0.0/0"))
	builder.AddPrefix(netip.MustParsePrefix("::/0"))
	for _, v := range p.Exclude {
		prefix, err := netip.ParsePrefix(v)
		if err != nil {
			return nil, err
		}
		builder.RemovePrefix(prefix)
	}
	set, err := builder.IPSet()
	if err != nil {
		return nil, err
	}
	if p.DNSHijack && !set.Contains(netip.MustParseAddr("172.22.44.2")) && mobileTunnel {
		return nil, errors.New("排除网段包含内部 DNS 地址 172.22.44.2")
	}
	var result []string
	for _, prefix := range set.Prefixes() {
		result = append(result, prefix.String())
	}
	if len(result) == 0 || mobileTunnel && len(result) > 512 {
		return nil, errors.New("排除后的 VPN 路由数量无效，请缩小范围")
	}
	return result, nil
}

// Android builds the routes itself even before API 33's excludeRoute.
func (e *Engine) TunSettings() (string, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	routes, err := e.tunPrefs.routes()
	if err != nil {
		return "", err
	}
	b, err := json.Marshal(map[string]any{"routes": routes, "mtu": e.tunPrefs.MTU, "dnsHijack": e.tunPrefs.DNSHijack})
	return string(b), err
}

func (e *Engine) loadTunPrefs() {
	e.loadTunPrefsWith(defaultTunPrefs())
}

func (e *Engine) loadTunPrefsWith(p TunPreferences) {
	e.tunPrefs = p
	b, err := os.ReadFile(filepath.Join(e.home, "tun.json"))
	if errors.Is(err, os.ErrNotExist) {
		return
	}
	settings := &p
	if err != nil || json.Unmarshal(b, &settings) != nil || settings == nil || p.normalize() != nil {
		e.warning = "TUN 配置损坏，已使用默认参数"
		return
	}
	e.tunPrefs = p
}

// Windows creates both the adapter and its routes here. Use the active
// profile (including overrides), never a preview or the DNS AAAA setting.
func (e *Engine) tunIPv6Enabled() bool {
	return runtime.GOOS != "windows" || e.liveConfig == nil || e.liveConfig.General.IPv6
}

func (e *Engine) tunOptions() LC.Tun {
	p := e.tunPrefs
	opts := LC.Tun{Enable: true, Device: "FlowLens", Stack: C.StackTypeMapping[p.Stack], MTU: uint32(p.MTU),
		AutoRoute: true, AutoDetectInterface: true, StrictRoute: p.Strict,
		Inet4Address: []netip.Prefix{netip.MustParsePrefix("172.22.44.1/30")}}
	ipv6 := e.tunIPv6Enabled()
	if ipv6 {
		opts.Inet6Address = []netip.Prefix{netip.MustParsePrefix("fd42:7072::1/126")}
	}
	if p.DNSHijack {
		opts.DNSHijack = []string{"any:53", "tcp://any:53"}
	}
	if runtime.GOOS == "windows" || runtime.GOOS == "linux" {
		for _, v := range p.Exclude {
			prefix := netip.MustParsePrefix(v)
			if ipv6 || prefix.Addr().Is4() {
				opts.RouteExcludeAddress = append(opts.RouteExcludeAddress, prefix)
			}
		}
	}
	return opts
}

func (e *Engine) networkAPI(w http.ResponseWriter, r *http.Request) {
	e.mu.Lock()
	defer e.mu.Unlock()
	switch r.Method {
	case "POST":
		if e.tunActive() {
			send(w, nil, errors.New("先关闭 TUN，再修改虚拟网卡设置"))
			return
		}
		// If an older client omits the stack, retain the current platform
		// default or the explicit choice loaded from disk.
		p := TunPreferences{Stack: e.tunPrefs.Stack}
		d := json.NewDecoder(r.Body)
		d.DisallowUnknownFields()
		if err := d.Decode(&p); err != nil || d.Decode(&struct{}{}) != io.EOF {
			send(w, nil, errors.New("无法读取 TUN 配置"))
			return
		}
		if err := p.normalize(); err != nil {
			send(w, nil, err)
			return
		}
		err := e.storePreference("tun.json", p)
		e.logAction("/flowlens/network", err)
		if err != nil {
			send(w, nil, err)
			return
		}
		e.tunPrefs = p
	case "GET":
	default:
		http.Error(w, "GET / POST", 405)
		return
	}
	send(w, map[string]any{"settings": e.tunPrefs, "defaults": defaultTunPrefs(), "active": e.tunActive(), "android": mobileTunnel}, nil)
}
