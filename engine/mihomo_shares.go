package engine

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"

	"go.yaml.in/yaml/v3"
)

// Parse user-provided links locally. Errors must never include the original
// text: even an ordinary net/url error can contain the complete credentials.
func decodeShareBase64(text string) (string, bool) {
	text = strings.TrimSpace(text)
	for _, encoding := range []*base64.Encoding{base64.StdEncoding, base64.RawStdEncoding, base64.URLEncoding, base64.RawURLEncoding} {
		b, err := encoding.DecodeString(text)
		if err == nil && len(b) > 0 && utf8.Valid(b) {
			return string(b), true
		}
	}
	return "", false
}

func shareContent(text string) (string, bool) {
	text = strings.TrimSpace(strings.TrimPrefix(text, "\ufeff"))
	if !strings.Contains(text, ":") {
		decoded, ok := decodeShareBase64(text)
		if !ok {
			return "", false
		}
		text = strings.TrimSpace(strings.TrimPrefix(decoded, "\ufeff"))
	}
	first, _, _ := strings.Cut(text, "\n")
	kind, _, link := strings.Cut(first, "://")
	return text, link && len(kind) > 0 && len(kind) < 24 && !strings.ContainsAny(kind, " \t{}[]:,")
}

func nodeTransport(result, row, previous map[string]any) error {
	kind := str(result["type"])
	invalid := errors.New("传输参数无效或需要高级 YAML")
	// The view deliberately omits request paths, which can contain secrets.
	// Preserve them only on an edit of the same node.
	pick := func(k string) any {
		if v, ok := row[k]; ok {
			return v
		}
		if kind == str(previous["type"]) {
			return previous[k]
		}
		return nil
	}
	if values := pick("alpn"); values != nil {
		list, ok := stringList(values)
		if !ok || len(list) > 10 || !slices.Contains([]string{"trojan", "vmess", "vless", "hysteria2", "tuic"}, kind) {
			return invalid
		}
		for _, item := range list {
			if !slices.Contains([]string{"h2", "h3", "http/1.1"}, item) {
				return invalid
			}
		}
		result["alpn"] = list
	}
	transport := pick("network")
	ws, grpc := pick("ws-opts"), pick("grpc-opts")
	if transport == nil && ws == nil && grpc == nil {
		return nil
	}
	if !slices.Contains([]string{"trojan", "vmess", "vless"}, kind) {
		return invalid
	}
	valid := func(s string) bool { return len(s) <= 2048 && !strings.ContainsAny(s, "\r\n\x00") }
	switch str(transport) {
	case "tcp":
		if ws != nil || grpc != nil {
			return invalid
		}
	case "ws":
		if grpc != nil {
			return invalid
		}
		opts, ok := ws.(map[string]any)
		if !ok && ws != nil {
			return invalid
		}
		target := map[string]any{}
		for k, v := range opts {
			switch k {
			case "path":
				path, ok := v.(string)
				if !ok || !strings.HasPrefix(path, "/") || !valid(path) {
					return invalid
				}
				target["path"] = path
			case "headers":
				values, ok := v.(map[string]any)
				if !ok || len(values) != 1 || !basicHost(str(values["Host"])) {
					return invalid
				}
				target[k] = map[string]any{"Host": values["Host"]}
			default:
				return invalid
			}
		}
		result["ws-opts"] = target
	case "grpc":
		opts, ok := grpc.(map[string]any)
		service := str(opts["grpc-service-name"])
		if ws != nil || !ok || len(opts) != 1 || service == "" || !valid(service) {
			return invalid
		}
		result["grpc-opts"] = map[string]any{"grpc-service-name": service}
	default:
		return invalid
	}
	result["network"] = transport
	return nil
}

func shareNetwork(node map[string]any, network, path, host, service string) {
	if network == "" || network == "tcp" {
		return
	}
	node["network"] = network
	switch network {
	case "ws":
		opts := map[string]any{}
		if path != "" {
			opts["path"] = path
		}
		if host != "" {
			opts["headers"] = map[string]any{"Host": host}
		}
		node["ws-opts"] = opts
	case "grpc":
		node["grpc-opts"] = map[string]any{"grpc-service-name": service}
	}
}

var unsafeLabel = regexp.MustCompile("(?i)://|%3a%2f%2f|(?:password|passwd|token|secret|uuid|authorization|api[_-]?key)\\s*[:=]|[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}")

func nodeLabelUnsafe(name string, node map[string]any) bool {
	if len(name) > 640 || !utf8.ValidString(name) || unsafeLabel.MatchString(name) ||
		strings.IndexFunc(name, func(r rune) bool { return unicode.IsControl(r) || unicode.In(r, unicode.Bidi_Control) }) >= 0 {
		return true
	}
	if unescaped, err := url.PathUnescape(name); err == nil {
		name = unescaped
	}
	if len(name) > 16 {
		if decoded, ok := decodeShareBase64(name); ok && strings.Contains(decoded, ":") {
			return true
		}
	}
	for _, field := range []string{"username", "password", "uuid"} {
		if secret := str(node[field]); secret != "" && (name == secret || len(secret) > 3 && strings.Contains(name, secret)) {
			return true
		}
	}
	return false
}

func shareLabel(node map[string]any) string {
	name := strings.TrimSpace(str(node["name"]))
	if name == "" || utf8.RuneCountInString(name) > 120 || strings.ContainsAny(name, ",@?#\\") || nodeLabelUnsafe(name, node) {
		return strings.ToUpper(str(node["type"])) + " 节点"
	}
	return name
}

func parseShareLink(line string) (map[string]any, error) {
	invalid := errors.New("无法解析分享链接，请检查协议、地址和认证参数")
	unsupported := errors.New("链接包含不支持的参数，请使用完整 Clash YAML")
	scheme, body, ok := strings.Cut(line, "://")
	if !ok || len(body) > 16384 || strings.ContainsAny(body, "\r\n\x00") {
		return nil, invalid
	}
	scheme = strings.ToLower(scheme)
	if scheme == "vmess" && !strings.Contains(body, "@") {
		decoded, ok := decodeShareBase64(body)
		var x map[string]any
		if !ok || json.Unmarshal([]byte(decoded), &x) != nil {
			return nil, invalid
		}
		if !slices.Contains([]string{"", "none", "tls"}, str(x["tls"])) || !slices.Contains([]string{"", "none"}, str(x["type"])) {
			return nil, unsupported
		}
		row := map[string]any{"name": str(x["ps"]), "type": "vmess", "server": str(x["add"]), "port": x["port"], "uuid": str(x["id"]), "tls": str(x["tls"]) == "tls"}
		if x["aid"] != nil && x["aid"] != "" {
			row["alterId"] = x["aid"]
		}
		if str(x["scy"]) != "" {
			row["cipher"] = x["scy"]
		}
		if str(x["sni"]) != "" {
			row["servername"] = x["sni"]
		}
		if str(x["alpn"]) != "" {
			row["alpn"] = strings.Split(str(x["alpn"]), ",")
		}
		shareNetwork(row, str(x["net"]), str(x["path"]), str(x["host"]), str(x["path"]))
		row["name"] = shareLabel(row)
		return localNode(row, nil)
	}
	if scheme == "ss" {
		authority, fragment, _ := strings.Cut(body, "#")
		if !strings.Contains(authority, "@") {
			decoded, ok := decodeShareBase64(authority)
			if !ok {
				return nil, invalid
			}
			idx := strings.LastIndexByte(decoded, '@')
			if idx <= 0 {
				return nil, invalid
			}
			line = "ss://" + base64.RawURLEncoding.EncodeToString([]byte(decoded[:idx])) + decoded[idx:] + "#" + fragment
		}
	}
	u, err := url.Parse(line)
	if err != nil || u.Hostname() == "" || (u.Path != "" && u.Path != "/") {
		return nil, invalid
	}
	query, err := url.ParseQuery(u.RawQuery)
	if err != nil {
		return nil, invalid
	}
	for k, v := range query {
		if len(v) != 1 {
			return nil, invalid
		}
		switch k {
		case "type", "path", "host", "serviceName", "sni", "peer", "security", "tls", "alpn", "udp", "remarks", "name", "scy", "aid":
		case "flow", "plugin", "obfs", "fp", "pbk", "sid", "headerType", "encryption":
			if v[0] != "" && v[0] != "none" {
				return nil, unsupported
			}
		case "allowInsecure", "insecure", "skip-cert-verify":
			if v[0] != "false" && v[0] != "0" {
				return nil, errors.New("不接受关闭证书校验的分享链接")
			}
		default:
			return nil, unsupported
		}
	}
	if !slices.Contains([]string{"", "none", "tls"}, query.Get("security")) {
		return nil, unsupported
	}
	name := u.Fragment
	if name == "" {
		name = query.Get("remarks")
	}
	if name == "" {
		name = query.Get("name")
	}
	port := u.Port()
	if port == "" && (scheme == "hy2" || scheme == "hysteria2") {
		port = "443"
	}
	username, password := u.User.Username(), ""
	if v, ok := u.User.Password(); ok {
		password = v
	}
	node := map[string]any{"type": scheme, "name": name, "server": u.Hostname(), "port": port}
	if query.Has("udp") {
		b, err := strconv.ParseBool(query.Get("udp"))
		if err != nil {
			return nil, invalid
		}
		node["udp"] = b
	}
	if alpn := query.Get("alpn"); alpn != "" {
		node["alpn"] = strings.Split(alpn, ",")
	}
	sni := query.Get("sni")
	if sni == "" {
		sni = query.Get("peer")
	}
	tls := query.Get("security") == "tls"
	if query.Has("tls") {
		b, err := strconv.ParseBool(query.Get("tls"))
		if err != nil {
			return nil, invalid
		}
		tls = tls || b
	}
	switch scheme {
	case "socks", "socks5", "socks5h", "http", "https":
		if strings.HasPrefix(scheme, "socks") {
			node["type"] = "socks5"
		} else {
			node["type"] = "http"
		}
		if username != "" && password == "" {
			auth, ok := decodeShareBase64(username)
			if !ok {
				return nil, invalid
			}
			username, password, ok = strings.Cut(auth, ":")
			if !ok {
				return nil, invalid
			}
		}
		node["username"], node["password"], node["tls"] = username, password, tls || scheme == "https"
	case "ss":
		if password == "" {
			auth, ok := decodeShareBase64(username)
			if !ok {
				return nil, invalid
			}
			username, password, ok = strings.Cut(auth, ":")
			if !ok {
				return nil, invalid
			}
		}
		node["cipher"], node["password"] = username, password
	case "trojan", "hysteria2", "hy2":
		if scheme == "hy2" {
			node["type"] = "hysteria2"
		}
		if password != "" {
			username += ":" + password
		}
		node["password"] = username
	case "tuic":
		node["uuid"], node["password"] = username, password
	case "vless", "vmess":
		if password != "" {
			return nil, invalid
		}
		node["uuid"], node["tls"] = username, tls
		if sni != "" {
			node["servername"] = sni
			sni = ""
		}
		if query.Get("scy") != "" {
			node["cipher"] = query.Get("scy")
		}
		if query.Get("aid") != "" {
			node["alterId"] = query.Get("aid")
		}
	default:
		return nil, errors.New("暂不支持此节点协议")
	}
	if sni != "" {
		node["sni"] = sni
	}
	shareNetwork(node, query.Get("type"), query.Get("path"), query.Get("host"), query.Get("serviceName"))
	node["name"] = shareLabel(node)
	return localNode(node, nil)
}

func parseShareList(text string) ([]any, error) {
	names := map[string]bool{}
	var rows []any
	for i, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if len(rows) >= maxLocalNodes {
			return nil, errors.New("分享节点超过 2000 项")
		}
		row, err := parseShareLink(line)
		if err != nil {
			return nil, fmt.Errorf("分享链接第 %d 行：%w", i+1, err)
		}
		label := str(row["name"])
		for n := 2; names[str(row["name"])]; n++ {
			row["name"] = fmt.Sprintf("%s %d", label, n)
		}
		names[str(row["name"])] = true
		rows = append(rows, row)
	}
	if len(rows) == 0 {
		return nil, errors.New("未找到分享节点")
	}
	return rows, nil
}

// Only call for URL lists and Base64 subscriptions. Never reinterpret the
// original YAML of a Clash profile or include raw links in the generated YAML.
func subscriptionNodesYAML(data []byte) ([]byte, error) {
	if len(data) > 12<<20 {
		return nil, errors.New("订阅内容超过 12 MiB")
	}
	links, ok := shareContent(string(data))
	if !ok {
		return nil, errors.New("需要有效的节点分享链接或 Base64 订阅内容")
	}
	nodes, err := parseShareList(links)
	if err != nil {
		return nil, err
	}
	names := map[string]bool{}
	for _, v := range nodes {
		names[str(v.(map[string]any)["name"])] = true
	}
	group := "订阅节点"
	for n := 2; names[group]; n++ {
		group = fmt.Sprintf("订阅节点 %d", n)
	}
	result, err := yaml.Marshal(map[string]any{
		"mode": "rule", "proxies": nodes, "proxy-groups": []any{map[string]any{"name": group, "type": "select", "include-all": true}},
		"rules": []string{"DOMAIN,localhost,DIRECT", "DOMAIN-SUFFIX,local,DIRECT", "GEOIP,PRIVATE,DIRECT,no-resolve", "MATCH," + group},
	})
	if err != nil || len(result) > 12<<20 {
		return nil, errors.New("无法转换分享订阅或结果超过 12 MiB")
	}
	return result, nil
}
