package engine

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/config"
	"github.com/skip2/go-qrcode"
)

func TestShareSubscription(t *testing.T) {
	before := slices.Clone(config.GetProxyNameList())
	defer config.SetProxyNameList(before)
	const id = "00000000-0000-4000-8000-000000000001"
	const secret = "fixture-secret"
	b64 := func(s string) string { return base64.RawURLEncoding.EncodeToString([]byte(s)) }
	v2, _ := json.Marshal(map[string]any{"ps": "V2", "add": "test.invalid", "port": "8443", "net": "ws", "tls": "tls", "sni": "test.invalid", "path": "/fixture-secret", "host": "test.invalid", "id": id})
	links := []string{
		"https://sample:fixture-secret@test.invalid:8080#订阅节点",
		"socks5://" + b64("sample:fixture-secret") + "@test.invalid:1080#重复",
		"ss://" + b64("aes-256-gcm:fixture-secret") + "@test.invalid:443#重复",
		"ss://" + b64("aes-128-gcm:fixture-secret@test.invalid:443") + "#旧格式",
		"vmess://" + b64(string(v2)),
		"vless://" + id + "@test.invalid:443?type=grpc&serviceName=fixture-secret&security=tls#V",
		"trojan://fixture-secret@test.invalid:443?type=tcp&sni=test.invalid#T",
		"hy2://fixture-secret@test.invalid:443?sni=test.invalid#H",
		"tuic://" + id + ":fixture-secret@test.invalid:443?alpn=h3#Q",
		"http://test.invalid:8081#NoAuth",
	}
	text := strings.Join(links, "\r\n")
	if _, ok := shareContent(editorFixture); ok {
		t.Fatal("ordinary Clash YAML classified as a share list")
	}
	for _, source := range []string{text, b64(text), base64.StdEncoding.EncodeToString([]byte(text))} {
		rows, err := importNodes(source, nil)
		if err != nil || len(rows) != len(links) {
			t.Fatalf("wrong local import count: %d, %v", len(rows), err)
		}
		if rows[2].(map[string]any)["name"] != "重复 2" {
			t.Fatal("duplicate link labels were not disambiguated")
		}
		p := Profile{YAML: DefaultProfile, Overrides: map[string]any{localNodes: rows}}
		raw, err := rawProfile(p)
		if err != nil {
			t.Fatal(err)
		}
		view, secrets := (&Engine{token: "fixture"}).profileView(p, raw)
		data, _ := json.Marshal(view)
		if strings.Contains(string(data), secret) || strings.Contains(string(data), id) || strings.Contains(string(data), b64(text)) {
			t.Fatal("credential appeared in public view")
		}
		p.Overrides, err = editOverrides(p.Overrides, map[string]any{localNodes: view[localNodes]}, view, secrets)
		if err != nil {
			t.Fatal(err)
		}
		raw, err = rawProfile(p)
		if err != nil || raw.Proxy[4]["ws-opts"].(map[string]any)["path"] != "/fixture-secret" || raw.Proxy[5]["grpc-opts"].(map[string]any)["grpc-service-name"] != secret {
			t.Fatal("masked transport was lost")
		}
		yaml, err := subscriptionNodesYAML([]byte(source))
		if err != nil {
			t.Fatal(err)
		}
		parsed, err := compileProfile(Profile{YAML: string(yaml)})
		if err != nil || parsed.Proxies["订阅节点 2"] == nil || parsed.Proxies["V2"] == nil {
			t.Fatalf("normalized subscription failed core validation: %v", err)
		}
	}
}

func TestShareRejectsPartialOrSensitiveFailures(t *testing.T) {
	for _, bad := range []string{
		"https://example.invalid/fixture-secret",
		"https://sample:fixture-secret@invalid:port",
		"http://test.invalid:8080\nbad://fixture-secret",
		"trojan://fixture-secret@test.invalid:443?allowInsecure=1",
		"ss://fixture-secret",
		"vmess://bad-fixture-secret",
		"vless://fixture-secret@test.invalid:443",
		"trojan://fixture-secret@测试.invalid:443#上海\nhttp://bad%ZZ:fixture-secret@host.example:443",
		"proxies:\n - {name: fixture-secret, type: http, server: test.invalid, port: 8080, username: test, password: fixture-secret}",
	} {
		if records, err := importNodes(bad, nil); err == nil || len(records) != 0 || strings.Contains(err.Error(), "fixture-secret") {
			t.Fatal("accepted partial list or exposed credentials")
		}
	}
}

func TestShareMultilingualLabelsAndCredentialMask(t *testing.T) {
	text := "https://reader:fixture-secret@test.invalid:8443#%E6%9D%B1%E4%BA%AC%20%E6%B8%AC%E8%A9%A6%20%F0%9F%87%AF%F0%9F%87%B5\n" +
		"https://reader:fixture-secret@test.invalid:8443#用户%20fixture-secret\n" +
		"https://reader:fixture-secret@test.invalid:8443#https%3A%2F%2Freader%3Afixture-secret%40test.invalid\n" +
		"https://reader:fixture-secret@test.invalid:8443#العربية\n" +
		"https://reader:fixture-secret@test.invalid:8443#%E2%80%AEname"
	rows, err := importNodes(text, nil)
	if err != nil || len(rows) != 5 {
		t.Fatalf("multilingual import %v", err)
	}
	if rows[0].(map[string]any)["name"] != "東京 測試 🇯🇵" || rows[3].(map[string]any)["name"] != "العربية" {
		t.Fatal("lost valid multilingual label")
	}
	data, _ := json.Marshal(localNodeView(rows))
	for _, value := range []string{"\u202e", "fixture-secret", "reader", "%40", "https://"} {
		if strings.Contains(string(data), value) {
			t.Fatal("sensitive or misleading name was exposed")
		}
	}
}

func TestShareQrImage(t *testing.T) {
	raw, err := qrcode.Encode("https://sample:fixture-secret@test.invalid:8118#test", qrcode.Medium, 256)
	if err != nil {
		t.Fatal(err)
	}
	rows, err := importNodes("qr-image:"+base64.StdEncoding.EncodeToString(raw), nil)
	if err != nil || len(rows) != 1 || rows[0].(map[string]any)["name"] != "test" {
		t.Fatalf("QR decoding failed: %v", err)
	}
	if _, err = importNodes("qr-image:invalid", nil); err == nil {
		t.Fatal("bad image accepted")
	}
}

type marketTransport func(*http.Request) (*http.Response, error)

func (f marketTransport) RoundTrip(req *http.Request) (*http.Response, error) { return f(req) }

func TestRuleMarketImmutableSnapshot(t *testing.T) {
	e := &Engine{home: t.TempDir(), profile: Profile{YAML: editorFixture}}
	request := func(remote bool, method, body string, code int) {
		t.Helper()
		w := httptest.NewRecorder()
		e.dispatch(w, httptest.NewRequest(method, "/flowlens/rule-market", strings.NewReader(body)), remote)
		if w.Code != code {
			t.Fatalf("catalog API: %d", w.Code)
		}
	}
	request(true, "GET", "", 403)
	request(false, "GET", "", 200)
	request(false, "POST", "{\"id\":\"https://untrusted.invalid\"}", 400)
	request(false, "POST", "{\"id\":\"apple\",\"url\":\"https://untrusted.invalid\"}", 400)
	var body = "payload:\n - '+.example.test'\n - '+.example.test'\n - 'dev.test'\n"
	code := 200
	fetch := func() (map[string]any, error) {
		return readMarketSet(context.Background(), marketTransport(func(req *http.Request) (*http.Response, error) {
			if req.URL.String() != marketBase+"apple.txt" {
				t.Fatal("unexpected download URL")
			}
			return &http.Response{Request: req, StatusCode: code, Header: http.Header{"Location": []string{"https://untrusted.invalid"}}, Body: io.NopCloser(strings.NewReader(body))}, nil
		}), "apple")
	}
	row, err := fetch()
	if err != nil || len(row["payload"].([]string)) != 2 {
		t.Fatalf("valid catalog did not load: %v", err)
	}
	edits, err := editSets(nil, []any{row})
	if err != nil {
		t.Fatal(err)
	}
	e.profile.Overrides = map[string]any{localSets: edits}
	raw, err := rawProfile(e.profile)
	if err != nil || raw.RuleProvider["Apple 服务"]["type"] != "inline" || raw.RuleProvider["Apple 服务"]["market"] != nil {
		t.Fatal("invalid raw rule set")
	}
	previous, _ := json.Marshal(e.profile)
	for _, bad := range []string{"payload: []", "payload: [https://untrusted.invalid]", "payload:\n  - a.test\nproxy-groups: []", "payload: []\n---\npayload: [ok.test]"} {
		body = bad
		if _, err = fetch(); err == nil {
			t.Fatal("invalid snapshot accepted")
		}
	}
	code, body = 302, "payload: [example.test]"
	if _, err = fetch(); err == nil {
		t.Fatal("redirect accepted")
	}
	after, _ := json.Marshal(e.profile)
	if string(previous) != string(after) {
		t.Fatal("download changed active rules")
	}
}
