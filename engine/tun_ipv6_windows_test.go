package engine

import (
	"strings"
	"testing"

	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/listener/sing_tun"
)

func TestWindowsTUNProfileIPv6(t *testing.T) {
	defer config.SetProxyNameList(config.GetProxyNameList())
	for _, tc := range []struct {
		name, yaml string
		overrides  map[string]any
		ipv6       bool
	}{
		{"default", "", nil, true},
		{"disabled", "ipv6: false\ndns:\n  ipv6: false\n", nil, false},
		{"DNS alone", "ipv6: true\ndns:\n  ipv6: false\n", nil, true},
		{"disable in editor", "ipv6: true\n", map[string]any{"ipv6": false}, false},
		{"enable in editor", "ipv6: false\n", map[string]any{"ipv6": true}, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			cfg, err := compileProfile(Profile{YAML: tc.yaml + DefaultProfile, Overrides: tc.overrides})
			if err != nil {
				t.Fatal(err)
			}
			defer closeProviders(cfg)
			e := &Engine{liveConfig: cfg, tunPrefs: defaultTunPrefs()}
			e.tunPrefs.Exclude = []string{"fc00::/7", "10.0.0.0/8"}
			opts := e.tunOptions()
			if (len(opts.Inet6Address) != 0) != tc.ipv6 || len(opts.Inet4Address) != 1 || !opts.AutoRoute || len(opts.DNSHijack) != 2 {
				t.Fatalf("wrong address families or DNS settings: %+v", opts)
			}
			if got := opts.RouteExcludeAddress; len(got) == 0 || got[len(got)-1].String() != "10.0.0.0/8" || (len(got) == 2) != tc.ipv6 || len(e.tunPrefs.Exclude) != 2 {
				t.Fatal("wrong or lost exclusions", got, e.tunPrefs.Exclude)
			}
		})
	}
}

func TestWindowsTUNPendingIPv6(t *testing.T) {
	e := &Engine{liveConfig: &config.Config{General: &config.General{IPv6: true}}}
	if e.tunRouteNotice() != "" {
		t.Fatal("inactive TUN reported a pending change")
	}
	// A listener without any IPv6 prefixes models the existing IPv4-only adapter.
	e.platform.tun = &sing_tun.Listener{}
	status := map[string]any{}
	e.residentStatus(status)
	if status["warning"] != e.tunRouteNotice() || !strings.Contains(e.tunRouteNotice(), "启用 IPv6") || e.warning != "" || !e.tunActive() {
		t.Fatal("missing pending change or changed live state", status)
	}
	e.liveConfig.General.IPv6 = false
	e.residentStatus(status)
	if status["warning"] != "" {
		t.Fatal("rollback must clear the notice", status)
	}
}
