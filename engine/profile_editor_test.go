//go:build windows

package engine

import (
	"bytes"
	"encoding/json"
	"maps"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	RC "github.com/metacubex/mihomo/rules/common"
	"github.com/metacubex/mihomo/tunnel"
)

func TestProfilePrivateRule(t *testing.T) {
	defer config.SetProxyNameList(config.GetProxyNameList())
	p, err := parseProfile("geodata-mode: true\nrules:\n - DOMAIN,example.test,REJECT\n - GEOIP,PRIVATE,DIRECT,no-resolve\n - SRC-GEOIP,private,REJECT\n - MATCH,DIRECT\n")
	if err != nil {
		t.Fatal(err)
	}
	if len(p.Rules) != 4 || p.Rules[0].Adapter() != "REJECT" || p.Rules[3].RuleType() != C.MATCH {
		t.Fatal("rule order changed")
	}
	helper := C.RuleMatchHelper{ResolveIP: func() { t.Fatal("unexpected DNS lookup for no-resolve") }}
	for _, a := range []string{"10.2.0.1", "172.20.1.1", "192.168.2.3", "100.96.1.1", "198.18.3.2", "::1", "fd55::9", "fe80::5"} {
		ip := netip.MustParseAddr(a)
		if ok, out := p.Rules[1].Match(&C.Metadata{DstIP: ip}, helper); !ok || out != "DIRECT" {
			t.Errorf("private %s", a)
		}
		if ok, out := p.Rules[2].Match(&C.Metadata{SrcIP: ip}, helper); !ok || out != "REJECT" {
			t.Errorf("src %s", a)
		}
	}
	for _, a := range []string{"1.1.1.1", "223.5.5.5", "2400:3200::1"} {
		if ok, _ := p.Rules[1].Match(&C.Metadata{DstIP: netip.MustParseAddr(a)}, helper); ok {
			t.Fatalf("unexpected match %s", a)
		}
	}
}

func TestProfileQuickMode(t *testing.T) {
	defer tunnel.SetMode(tunnel.Mode())
	e := &Engine{home: t.TempDir(), profile: Profile{YAML: editorFixture, Overrides: map[string]any{"ipv6": false}}}
	if err := e.setProfileMode("global"); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(filepath.Join(e.home, "routing.json"))
	if err != nil {
		t.Fatal(err)
	}
	var saved Profile
 b,err=e.openSettings(b); if err!=nil {t.Fatal(err)}
	if err = json.Unmarshal(b, &saved); err != nil {
		t.Fatal(err)
	}
	raw, err := rawProfile(saved)
	if err != nil || raw.Mode != tunnel.Global || tunnel.Mode() != tunnel.Global || raw.IPv6 || saved.YAML != editorFixture {
		t.Fatal("quick mode was not persisted")
	}
	if err := os.Mkdir(filepath.Join(e.home, "routing.json.new"), 0700); err != nil {
		t.Fatal(err)
	}
	if e.setProfileMode("direct") == nil || tunnel.Mode() != tunnel.Global || e.profile.Overrides["mode"] != "global" {
		t.Fatal("mode changed despite save failure")
	}
	if e.setProfileMode("unknown") == nil {
		t.Fatal("invalid mode accepted")
	}
}

// TestNetwork has already installed the bundled GeoIP and GeoSite resources
// in its isolated home. Preflight the same payload the quick editor sends.
func testQuickConfig(t *testing.T, e *Engine) {
	const source = `proxies:
  - {name: fixture, type: http, server: proxy.test, port: 443}
proxy-providers:
  extra:
    type: inline
    payload:
      - {name: provider, type: http, server: other.test, port: 443}
rules: ["MATCH,DIRECT"]
`
	mode := tunnel.Mode()
	defer config.SetProxyNameList(config.GetProxyNameList())
	geoRules := map[string]*RC.GEOIP{}
	for _, geo := range []string{"true", "false"} {
		cfg, err := parseProfile("geodata-mode: " + geo + "\nrules: [\"GEOIP,CN,DIRECT,no-resolve\"]\n")
		if err != nil {
			t.Fatal(err)
		}
		rule := cfg.Rules[0]
		if wrapped, ok := rule.(C.RuleWrapper); ok {
			rule = wrapped.Unwrap()
		}
		geoRules[geo] = rule.(*RC.GEOIP)
		preview := &Engine{home: e.home, token: "preview", profile: Profile{YAML: source + "geodata-mode: " + geo + "\n"}}
		get := httptest.NewRecorder()
		preview.configEditor(get, httptest.NewRequest("GET", "/procs/config", nil))
		var result struct{ Data map[string]any }
		if err := json.Unmarshal(get.Body.Bytes(), &result); err != nil || get.Code != 200 {
			t.Fatalf("GET config: %s", get.Body.String())
		}
		for _, kind := range []string{"select", "url-test", "fallback"} {
			group := map[string]any{"name": "FlowLens 快速策略", "type": kind, "proxies": []string{}, "use": []string{}, "include-all": true}
			if kind != "select" {
				group["url"], group["interval"], group["lazy"] = "https://www.gstatic.com/generate_204", 300, true
			}
			if kind == "url-test" {
				group["tolerance"] = 50
			}
			for _, china := range []bool{false, true} {
				rules := []string{"DOMAIN,localhost,DIRECT", "DOMAIN-SUFFIX,local,DIRECT", "DOMAIN-SUFFIX,lan,DIRECT", "GEOIP,PRIVATE,DIRECT,no-resolve"}
				if china {
					rules = append(rules, "GEOSITE,cn,DIRECT", "GEOIP,CN,DIRECT")
				}
				body, _ := json.Marshal(editorRequest{Revision: str(result.Data["revision"]), CheckOnly: true, Changes: map[string]any{
					"proxy-groups": []any{group},
					"rules":        append(rules, "MATCH,FlowLens 快速策略"),
				}})
				rr := httptest.NewRecorder()
				preview.configEditor(rr, httptest.NewRequest("POST", "/procs/config", bytes.NewReader(body)))
				if rr.Code != 200 || !strings.Contains(rr.Body.String(), `"include-all":true`) || !strings.Contains(rr.Body.String(), "MATCH,FlowLens 快速策略") {
					t.Fatalf("geodata-mode=%s, group=%s: %s", geo, kind, rr.Body.String())
				}
				if preview.profile.Overrides != nil || tunnel.Mode() != mode {
					t.Fatal("quick preview changed the active configuration")
				}
			}
		}
	}
	// Both rules outlive the parser's temporary global settings. Only the DAT
	// matcher has a record count. Both libraries should resolve the same CN IP.
	ip := netip.MustParseAddr("223.5.5.5")
	if geoRules["true"].GetRecodeSize() == 0 || geoRules["false"].GetRecodeSize() != 0 ||
		!geoRules["true"].MatchIp(ip) || !geoRules["false"].MatchIp(ip) {
		t.Fatal("preview switched the database of an existing GeoIP rule")
	}
}

const editorFixture = `mode: rule
mixed-port: 9090
external-controller: 127.0.0.1:9999
tun: {enable: true}
dns:
  enable: false
  listen: 127.0.0.1:8053
  nameserver: ["https://dns.example/dns-query?api=fixture-secret"]
  use-hosts: false
proxies:
  - {name: P1, type: http, server: proxy.test, port: 443, username: fixture-secret-user, password: fixture-secret-value, tls: true}
proxy-groups:
  - {name: S1, type: select, proxies: [P1, DIRECT], hidden: true, icon: https://cdn.test/fixture-secret.png}
  - {name: S2, type: select, proxies: [S1, DIRECT]}
rules:
  - GEOIP,PRIVATE,S1,no-resolve
  - AND,((NETWORK,TCP),(DOMAIN-SUFFIX,test)),S1
  - MATCH,S2
`

func TestProfileEditorAPI(t *testing.T) {
	e := &Engine{home: t.TempDir(), token: "demo", profile: Profile{YAML: editorFixture, URL: "https://example.test/fixture-secret", Auto: true}}
	saved := filepath.Join(e.home, "routing.json")
	mode := tunnel.Mode()
	names := slices.Clone(config.GetProxyNameList())
	invoke := func(method string, body any, status int) map[string]any {
		t.Helper()
		data, _ := json.Marshal(body)
		rr := httptest.NewRecorder()
		e.dispatch(rr, httptest.NewRequest(method, "/procs/config", bytes.NewReader(data)), false)
		if strings.Contains(rr.Body.String(), "fixture-secret") {
			t.Fatal("credential leaked")
		}
		if rr.Code != status {
			t.Fatalf("HTTP %d: %s", rr.Code, rr.Body.String())
		}
		var response struct{ Data map[string]any }
		if err := json.Unmarshal(rr.Body.Bytes(), &response); err != nil {
			t.Fatal(err)
		}
		return response.Data
	}
	before := invoke("GET", nil, 200)
	revision := before["revision"]
	groups := before["proxy-groups"].([]any)
	groups[0].(map[string]any)["name"] = "Updated"
	denial := httptest.NewRecorder()
	e.dispatch(denial, httptest.NewRequest("GET", "/procs/config", nil), true)
	if denial.Code != 403 {
		t.Fatal("paired device access")
	}
	changes := map[string]any{"mode": "global", "proxy-groups": groups, "dns": map[string]any{"enable": true}, "ipv6": false}
	request := editorRequest{Revision: str(revision), CheckOnly: true, Changes: changes}
	preview := invoke("POST", request, 200)
	if preview["mode"] != "global" || preview["ipv6"] != false || preview["revision"] != revision || preview["dns"].(map[string]any)["enable"] != true {
		t.Fatal("wrong preview")
	}
	if s := preview["rules"].([]any); s[0] != "GEOIP,PRIVATE,Updated,no-resolve" || s[1] != "AND,((NETWORK,TCP),(DOMAIN-SUFFIX,test)),Updated" {
		t.Fatal("renamed targets")
	}
	for _, bad := range []map[string]any{
		{"mode": "unsupported"}, {"rules": []string{"DOMAIN,example.test,fixture-secret"}}, {"dns": map[string]any{"listen": ":9090"}},
		{"proxy-groups": []any{}}, {"proxies": []any{}}, {"tun": true},
	} {
		invoke("POST", editorRequest{Revision: str(revision), Changes: bad}, 400)
	}
	invoke("POST", editorRequest{Revision: "stale", Changes: changes}, 400)
	if _, err := os.Stat(saved); !os.IsNotExist(err) {
		t.Fatal("preflight wrote to disk")
	}
	if tunnel.Mode() != mode || !slices.Equal(config.GetProxyNameList(), names) || e.profile.Overrides != nil || e.profile.YAML != editorFixture {
		t.Fatal("active state changed")
	}
	if err := e.save(e.profile); err != nil {
		t.Fatal(err)
	}
	old, _ := os.ReadFile(saved)
	if err := os.Mkdir(saved+".new", 0700); err != nil {
		t.Fatal(err)
	}
	request.CheckOnly = false
	invoke("POST", request, 400)
	after, _ := os.ReadFile(saved)
	if !bytes.Equal(old, after) || e.profile.Overrides != nil || tunnel.Mode() != mode || !slices.Equal(config.GetProxyNameList(), names) {
		t.Fatal("failed save changed state")
	}
}

func TestProfileEditorRefresh(t *testing.T) {
	e := &Engine{token: "demo"}
	p := Profile{YAML: editorFixture, URL: "https://example.test/fixture-secret", Auto: true}
	for _, name := range []string{"Rename1", "Rename2"} {
		raw, err := rawProfile(p)
		if err != nil {
			t.Fatal(err)
		}
		view, secrets := e.profileView(p, raw)
		groups := slices.Clone(view["proxy-groups"].([]any))
		group := maps.Clone(groups[0].(map[string]any))
		group["name"] = name
		groups[0] = group
		patch := map[string]any{"proxy-groups": groups, "tcp-concurrent": true, "dns": map[string]any{"nameserver": view["dns"].(map[string]any)["nameserver"]}}
		p.Overrides, err = editOverrides(p.Overrides, patch, view, secrets)
		if err != nil {
			t.Fatal(err)
		}
		b, _ := json.Marshal(p)
		p = Profile{}
		if err := json.Unmarshal(b, &p); err != nil {
			t.Fatal(err)
		}
	}
	if p.YAML != editorFixture || !p.Auto || p.URL == "" {
		t.Fatal("source not preserved")
	}
	p.YAML = strings.Replace(p.YAML, "hidden: true", "hidden: false", 1)
	raw, err := rawProfile(p)
	if err != nil {
		t.Fatal(err)
	}
	if raw.DNS.Listen != "" || raw.Tun.Enable || raw.MixedPort != 0 || raw.ExternalController != "" {
		t.Fatal("service-owned settings leaked")
	}
	if raw.DNS.UseHosts || !raw.TCPConcurrent || !strings.Contains(raw.DNS.NameServer[0], "fixture-secret") || raw.Proxy[0]["password"] != "fixture-secret-value" {
		t.Fatal("settings changed")
	}
	names, _ := stringList(raw.ProxyGroup[1]["proxies"])
	if raw.ProxyGroup[0]["name"] != "Rename2" || raw.ProxyGroup[0]["hidden"] != false || names[0] != "Rename2" || raw.Rule[0] != "GEOIP,PRIVATE,Rename2,no-resolve" {
		t.Fatal("overrides did not survive refresh")
	}
}

func TestProfileGroupKindsAndDNSOrder(t *testing.T) {
	defer config.SetProxyNameList(config.GetProxyNameList())
	e := &Engine{token: "test"}
	p := Profile{YAML: "proxies: []\nrules: [\"MATCH,DIRECT\"]\ndns:\n  nameserver-policy:\n    'z.test': 223.5.5.5\n    'a.test': 1.1.1.1\n"}
	raw, err := rawProfile(p)
	if err != nil {
		t.Fatal(err)
	}
	if pair := raw.DNS.NameServerPolicy.Oldest(); pair == nil || pair.Key != "z.test" {
		t.Fatal("DNS policy order was lost")
	}
	view, secrets := e.profileView(p, raw)
	groups := []any{}
	for _, kind := range []string{"select", "url-test", "fallback", "load-balance"} {
		g := map[string]any{"type": kind, "name": "test-" + kind, "proxies": []string{"DIRECT", "REJECT"}}
		if kind != "select" {
			g["url"] = "https://probe.test/generate_204"
			g["interval"] = float64(120)
		}
		if kind == "load-balance" {
			g["strategy"] = "round-robin"
		}
		groups = append(groups, g)
	}
	p.Overrides, err = editOverrides(nil, map[string]any{"mode": "direct", "proxy-groups": groups, "dns": map[string]any{"enable": true}}, view, secrets)
	if err != nil {
		t.Fatal(err)
	}
	data, _ := json.Marshal(p)
	p = Profile{}
	if err := json.Unmarshal(data, &p); err != nil {
		t.Fatal(err)
	}
	raw, err = rawProfile(p)
	if err != nil || raw.Mode != tunnel.Direct || !raw.DNS.Enable || len(raw.DNS.NameServer) == 0 {
		t.Fatalf("defaults: %v", err)
	}
	snapshot, secretMap := e.profileView(p, raw)
	reordered := snapshot["proxy-groups"].([]any)
	reordered = []any{reordered[3], reordered[2], reordered[1]}
	p.Overrides, err = editOverrides(p.Overrides, map[string]any{"proxy-groups": reordered}, snapshot, secretMap)
	if err != nil {
		t.Fatal(err)
	}
	selected, err := compileProfile(p)
	if err != nil {
		t.Fatal(err)
	}
	if selected.General.Mode != tunnel.Direct || selected.Proxies["test-load-balance"] == nil || selected.Proxies["test-select"] != nil {
		t.Fatal("selection override was lost")
	}
}
