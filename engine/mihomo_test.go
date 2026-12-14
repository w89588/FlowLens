package engine

import (
	"context"
	"encoding/json"
	"github.com/metacubex/mihomo/config"
	"net/http/httptest"
	"net/netip"
	"slices"
	"strings"
	"testing"
)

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

func TestMihomoLocalNodes(t *testing.T) {
	before := slices.Clone(config.GetProxyNameList())
	defer config.SetProxyNameList(before)
	source := Profile{YAML: editorFixture, URL: "https://sub.invalid/test", Auto: true}
	e := &Engine{token: "fixture", profile: source}
	imported, err := editOverrides(nil, map[string]any{"node-import": "proxies:\n - {name: Local1, type: http, server: local.test, port: 8080, username: fixture-secret-user, password: fixture-secret-pass}\n - {name: Local2, type: socks5, server: local.test, port: 1080, udp: true}"}, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	data, _ := json.Marshal(imported)
	if err = json.Unmarshal(data, &source.Overrides); err != nil {
		t.Fatal(err)
	}
	source.YAML = strings.ReplaceAll(source.YAML, "proxy.test", "refreshed.test")
	raw, err := rawProfile(source)
	if err != nil || len(raw.Proxy) != 3 || raw.Proxy[0]["server"] != "refreshed.test" {
		t.Fatalf("bad subscription refresh: %v", err)
	}
	view, secrets := e.profileView(source, raw)
	data, _ = json.Marshal(view)
	if strings.Contains(string(data), "fixture-secret") || len(view["proxies"].([]any)) != 1 {
		t.Fatal("leaked credentials or mixed source and local nodes")
	}
	e.profile = source
	for _, path := range []string{"/flowlens/profile", "/flowlens/config"} {
		// The original YAML editor may return its own imported YAML, but must
		// never expose credentials that belong only to the local extension.
		r := httptest.NewRecorder()
		e.dispatch(r, httptest.NewRequest("GET", path, nil), false)
		if r.Code != 200 || strings.Contains(r.Body.String(), "fixture-secret-pass") {
			t.Fatal("local password returned by ", path)
		}
	}
	editable := view[localNodes].([]any)
	item := editable[0].(map[string]any)
	item["name"] = "Renamed"
	source.Overrides, err = editOverrides(source.Overrides, map[string]any{localNodes: editable[:1]}, view, secrets)
	if err != nil {
		t.Fatal(err)
	}
	raw, err = rawProfile(source)
	if err != nil || len(raw.Proxy) != 2 || raw.Proxy[1]["name"] != "Renamed" || raw.Proxy[1]["password"] != "fixture-secret-pass" {
		t.Fatalf("lost password on rename: %v", err)
	}
	if _, err = compileProfile(source); err != nil {
		t.Fatal(err)
	}
	item["originalName"] = "Renamed"
	item["server"] = "changed.invalid"
	if _, err = editLocalNodes(source.Overrides[localNodes], editable[:1]); err == nil {
		t.Fatal("silently reused credential for a new address")
	}
	for _, entry := range []string{
		"[{name: Bad, type: http, server: local.test, port: 65536}]",
		"[{name: Bad, type: http, server: local.test, port: 8080, key: fixture-secret}]",
		"[{name: Bad, type: trojan, server: fixture-secret@local.test, port: 443}]",
		"[{name: Bad, type: trojan, server: local.test, port: 443}]",
	} {
		if _, err = importNodes(entry, nil); err == nil || strings.Contains(err.Error(), "fixture-secret") {
			t.Fatal("unsafe import")
		}
	}
	source.Overrides, err = editOverrides(source.Overrides, map[string]any{localNodes: []any{}}, view, secrets)
	if err != nil || source.Overrides[localNodes] != nil {
		t.Fatal("failed to remove all local nodes")
	}
}

func TestMihomoNodeProtocols(t *testing.T) {
	before := slices.Clone(config.GetProxyNameList())
	defer config.SetProxyNameList(before)
	const fixtureUUID = "00000000-0000-4000-8000-000000000001"
	nodes := []any{}
	for _, kind := range []string{"ss", "http", "socks5", "trojan", "vless", "vmess"} {
		node := map[string]any{"type": kind, "name": "test-" + kind, "server": "node.test", "port": 443}
		switch kind {
		case "ss", "trojan":
			node["password"] = "fixture-secret"
			if kind == "ss" {
				node["cipher"] = "aes-256-gcm"
			}
		case "vless", "vmess":
			node["uuid"] = fixtureUUID
			node["tls"] = true
		default:
			node["tls"] = true
		}
		nodes = append(nodes, node)
	}
	patch, err := editOverrides(nil, map[string]any{localNodes: nodes}, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	source := Profile{YAML: DefaultProfile, Overrides: patch}
	if _, err = compileProfile(source); err != nil {
		t.Fatal(err)
	}
	raw, err := rawProfile(source)
	if err != nil {
		t.Fatal(err)
	}
	view, _ := (&Engine{token: "fixture"}).profileView(source, raw)
	data, _ := json.Marshal(view)
	if bytesContain := string(data); strings.Contains(bytesContain, "fixture-secret") || strings.Contains(bytesContain, fixtureUUID) {
		t.Fatal("node credentials leaked")
	}
}

func TestMihomoVisualRouting(t *testing.T) {
	before := slices.Clone(config.GetProxyNameList())
	defer config.SetProxyNameList(before)
	source := Profile{YAML: "mode: rule\nproxies:\n - {name: Tokyo, type: http, server: test.invalid, port: 8080}\nrules:\n - MATCH,DIRECT\n"}
	e := &Engine{token: "fixture"}
	sets := []any{
		map[string]any{"name": "domainSet", "behavior": "domain", "type": "inline", "payload": []string{"+.test.invalid", "example.invalid"}},
		map[string]any{"name": "cidrSet", "behavior": "ipcidr", "type": "inline", "payload": []string{"192.0.2.0/24"}},
		map[string]any{"name": "classic", "behavior": "classical", "type": "inline", "payload": []string{"PROCESS-NAME,app.exe"}},
		map[string]any{"name": "external", "behavior": "domain", "type": "http", "format": "yaml", "url": "https://test.invalid/fixture-secret", "interval": 86400},
	}
	policy := []any{
		map[string]any{"domain": "+.z.test", "servers": []string{"https://example.test/dns-query?api=fixture-secret"}},
		map[string]any{"domain": "a.test", "servers": []string{"192.0.2.53"}},
	}
	changes := map[string]any{
		localSets: sets,
		"proxy-groups": []any{
			map[string]any{"name": "Japan", "type": "select", "include-all": true, "filter": "(?i)Tokyo|Japan", "exclude-filter": "expired"},
			map[string]any{"name": "Nested", "type": "select", "proxies": []string{"Japan", "DIRECT"}},
		},
		"rules": []string{"RULE-SET,domainSet,Nested", "RULE-SET,cidrSet,DIRECT", "RULE-SET,classic,Japan", "MATCH,DIRECT"},
		"dns": map[string]any{"enable": true, "nameserver-policy": policy, "fallback": []string{"192.0.2.11"}, "fallback-filter": map[string]any{
			"geoip": false, "geoip-code": "CN", "domain": []string{"+.backup.test"}, "ipcidr": []string{"240.0.0.0/4"},
		}},
	}
	patch, err := editOverrides(nil, changes, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	data, _ := json.Marshal(patch)
	if err = json.Unmarshal(data, &source.Overrides); err != nil {
		t.Fatal(err)
	}
	raw, err := rawProfile(source)
	if err != nil {
		t.Fatal(err)
	}
	if raw.DNS.NameServerPolicy.Oldest().Key != "+.z.test" || raw.DNS.FallbackFilter.GeoIP || len(raw.RuleProvider) != 4 {
		t.Fatal("lost ordered policies, fallback or rule providers")
	}
	view, secrets := e.profileView(source, raw)
	data, _ = json.Marshal(view)
	if strings.Contains(string(data), "fixture-secret") {
		t.Fatal("DNS / provider secret leaked")
	}
	// Reapply the sanitized view and preserve write-only HTTPS settings.
	source.Overrides, err = editOverrides(source.Overrides, map[string]any{localSets: view[localSets], "dns": map[string]any{"nameserver-policy": view["dns"].(map[string]any)["nameserver-policy"]}}, view, secrets)
	if err != nil {
		t.Fatal(err)
	}
	raw, err = rawProfile(source)
	if err != nil || !strings.Contains(str(raw.RuleProvider["external"]["url"]), "fixture-secret") || !sameValue(raw.DNS.NameServerPolicy.Oldest().Value, policy[0].(map[string]any)["servers"]) {
		t.Fatal("lost masked endpoints on second save")
	}
	if _, err = compileProfile(source); err != nil {
		t.Fatal(err)
	}
	for _, issue := range []map[string]any{
		{"proxy-groups": []any{map[string]any{"name": "Japan", "filter": "["}}},
		{"dns": map[string]any{"nameserver-policy": []any{policy[1], policy[1]}}},
		{localSets: []any{map[string]any{"name": "invalid", "type": "inline", "behavior": "ipcidr", "payload": []string{"bad"}}}},
	} {
		if _, err := editOverrides(source.Overrides, issue, view, secrets); err == nil {
			t.Fatal("accepted malformed visual setting")
		}
	}
}

func TestMihomoDNSQuery(t *testing.T) {
	e := &Engine{}
	denied := httptest.NewRecorder()
	e.dispatch(denied, httptest.NewRequest("POST", "/flowlens/dns-test", nil), true)
	if denied.Code != 403 {
		t.Fatal("remote DNS lookup allowed")
	}
	for domain, status := range map[string]int{"example.test": 200, "https://test.invalid": 400, "127.0.0.1": 400, "a.example,b.example": 400, "a.test:443": 400, "a..test": 400} {
		data, _ := json.Marshal(map[string]string{"domain": domain})
		w := httptest.NewRecorder()
		e.queryDNS(w, httptest.NewRequest("POST", "/flowlens/dns-test", strings.NewReader(string(data))), func(ctx context.Context, s string) ([]netip.Addr, error) {
			if _, ok := ctx.Deadline(); !ok || s != "example.test" {
				t.Fatal("invalid lookup accepted")
			}
			return []netip.Addr{netip.MustParseAddr("192.0.2.1")}, nil
		})
		if w.Code != status || status == 200 && !strings.Contains(w.Body.String(), "192.0.2.1") {
			t.Fatalf("%s response %d", domain, w.Code)
		}
	}
}
