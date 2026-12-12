package engine

import (
	"errors"
	"fmt"
	"maps"
	"net/netip"
	"regexp"
	"slices"
	"strconv"
	"strings"

	"github.com/metacubex/mihomo/config"
	"go.yaml.in/yaml/v3"
	"golang.org/x/net/idna"
)

const localNodes = "local-proxies"
const maxLocalNodes = 2000

// Keep the imported list intact. Only the local extension owns write-only
// credentials. A read or preview never includes them, even with empty values.
func localNodeView(v any) []any {
	rows, _ := v.([]any)
	result := make([]any, 0, len(rows))
	for _, row := range rows {
		x, _ := row.(map[string]any)
		item := map[string]any{"originalName": str(x["name"])}
		for _, key := range []string{"name", "type", "server", "port", "cipher", "tls", "udp", "sni", "servername", "alterId"} {
			if value, ok := x[key]; ok {
				item[key] = value
			}
		}
		result = append(result, item)
	}
	return result
}

func basicHost(server string) bool {
	if _, err := netip.ParseAddr(server); err == nil {
		return !strings.Contains(server, "%")
	}
	host, err := idna.Lookup.ToASCII(server)
	if err != nil || len(host) > 253 || strings.ContainsAny(host, "/@\\?#&:% \t\r\n") {
		return false
	}
	for _, part := range strings.Split(strings.TrimSuffix(host, "."), ".") {
		if len(part) == 0 || len(part) > 63 {
			return false
		}
	}
	return true
}

var uuidPattern = regexp.MustCompile("(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

// The form and batch import share a small whitelist. Extended transport,
// plugins, file access and other raw core options belong in the YAML editor.
func localNode(row, previous map[string]any) (map[string]any, error) {
	kind := str(row["type"])
	result := map[string]any{"name": strings.TrimSpace(str(row["name"])), "type": kind, "server": strings.TrimSpace(str(row["server"]))}
	port, err := strconv.Atoi(fmt.Sprint(row["port"]))
	if err != nil || port < 1 || port > 65535 || !basicHost(str(result["server"])) {
		return nil, errors.New("请检查服务器域名、IP 和端口")
	}
	result["port"] = port
	var writeOnly, fields []string
	switch kind {
	case "http", "socks5":
		writeOnly = []string{"username", "password"}
		fields = []string{"tls"}
		if kind == "http" {
			fields = append(fields, "sni")
		}
	case "ss":
		writeOnly = []string{"password"}
		fields = []string{"cipher"}
		if str(row["cipher"]) == "" {
			return nil, errors.New("缺少加密算法")
		}
	case "trojan":
		writeOnly = []string{"password"}
		fields = []string{"sni"}
	case "vmess", "vless":
		writeOnly = []string{"uuid"}
		fields = []string{"tls", "servername"}
		if kind == "vmess" {
			fields = append(fields, "cipher", "alterId")
		}
	default:
		return nil, errors.New("仅支持 HTTP、SOCKS5、SS、Trojan、VMess、VLESS 基础节点")
	}
	if kind != "http" {
		fields = append(fields, "udp")
	}
	for k, v := range row {
		switch {
		case k == "name" || k == "type" || k == "server" || k == "port" || k == "originalName" || slices.Contains(writeOnly, k):
			continue
		case !slices.Contains(fields, k):
			return nil, errors.New("包含基础表单不支持的参数，请使用高级 YAML")
		case k == "udp" || k == "tls":
			if _, ok := v.(bool); !ok {
				return nil, errors.New("TLS 或 UDP 开关应为布尔值")
			}
		case k == "alterId":
			n, err := strconv.Atoi(fmt.Sprint(v))
			if err != nil || n < 0 || n > 65535 {
				return nil, errors.New("alterId 无效")
			}
			v = n
		case k == "cipher":
			if !slices.Contains([]string{"auto", "aes-128-gcm", "aes-192-gcm", "aes-256-gcm", "chacha20-ietf-poly1305", "chacha20-poly1305", "xchacha20-ietf-poly1305", "2022-blake3-aes-128-gcm", "2022-blake3-aes-256-gcm", "2022-blake3-chacha20-poly1305"}, str(v)) {
				return nil, errors.New("请检查加密算法，其他算法请使用高级 YAML")
			}
		default:
			s, ok := v.(string)
			if !ok || s != "" && !basicHost(s) {
				return nil, errors.New("请检查 TLS 服务器名称")
			}
		}
		result[k] = v
	}
	if previous != nil {
		for _, key := range []string{"type", "server", "port", "tls", "sni", "servername"} {
			if fmt.Sprint(previous[key]) != fmt.Sprint(result[key]) && !(previous[key] == nil && (result[key] == "" || result[key] == false)) {
				for _, secret := range writeOnly {
					if _, ok := row[secret]; !ok && str(previous[secret]) != "" {
						return nil, errors.New("更改连接地址或 TLS 设置后请重新填写认证信息")
					}
				}
				break
			}
		}
	}
	for _, key := range writeOnly {
		x, present := row[key]
		if !present && str(previous["type"]) == kind {
			x, present = previous[key]
		}
		if present {
			s, ok := x.(string)
			if !ok || strings.ContainsAny(s, "\r\n") {
				return nil, errors.New("认证字段应为单行字符串，数字密码请使用引号")
			}
			if s != "" {
				result[key] = s
			}
		}
	}
	switch kind {
	case "vmess", "vless":
		if !uuidPattern.MatchString(str(result["uuid"])) {
			return nil, errors.New("请输入标准格式 UUID")
		}
		if kind == "vmess" && result["cipher"] == nil {
			result["cipher"] = "auto"
		}
		if kind == "vmess" && result["alterId"] == nil {
			result["alterId"] = 0
		}
	case "ss", "trojan":
		if str(result["password"]) == "" {
			return nil, errors.New("缺少认证密码")
		}
	case "http", "socks5":
		if (str(result["username"]) == "") != (str(result["password"]) == "") {
			return nil, errors.New("用户名和密码应同时填写或同时留空")
		}
	}
	return result, nil
}

func editLocalNodes(old, incoming any) ([]any, error) {
	rows, ok := incoming.([]any)
	if !ok || len(rows) > maxLocalNodes {
		return nil, errors.New("本地节点应为不超过 2000 项的列表")
	}
	byName := map[string]map[string]any{}
	previous, _ := old.([]any)
	for _, v := range previous {
		x, _ := v.(map[string]any)
		byName[str(x["name"])] = x
	}
	out := make([]any, 0, len(rows))
	seen := map[string]bool{}
	for i, v := range rows {
		x, _ := v.(map[string]any)
		origin := str(x["originalName"])
		if origin != "" && byName[origin] == nil {
			return nil, fmt.Errorf("local-proxies[%d] 原节点不存在或重复使用", i)
		}
		node, err := localNode(x, byName[origin])
		if err != nil {
			return nil, fmt.Errorf("local-proxies[%d] %w", i, err)
		}
		delete(byName, origin)
		name := str(node["name"])
		if name == "" || strings.ContainsAny(name, ",\r\n") || seen[name] {
			return nil, fmt.Errorf("local-proxies[%d] 节点名为空、重复或包含逗号", i)
		}
		seen[name] = true
		out = append(out, node)
	}
	return out, nil
}

func importNodes(text string, old any) ([]any, error) {
	if len(text) > 1<<20 {
		return nil, errors.New("每次最多导入 1 MiB 节点配置")
	}
	var data any
	if err := yaml.Unmarshal([]byte(text), &data); err != nil {
		return nil, errors.New("节点配置格式无效，请检查 YAML 或 JSON")
	}
	if root, ok := data.(map[string]any); ok {
		data = root["proxies"]
	}
	rows, ok := data.([]any)
	if !ok || len(rows) == 0 {
		return nil, errors.New("请粘贴 proxies 列表或节点数组")
	}
	additions, err := editLocalNodes(nil, rows)
	if err != nil {
		return nil, err
	}
	existing, _ := old.([]any)
	if len(existing)+len(additions) > maxLocalNodes {
		return nil, errors.New("本地节点总数不能超过 2000 项")
	}
	return append(slices.Clone(existing), additions...), nil
}

func appendLocalNodes(raw *config.RawConfig, value any) error {
	rows, err := editLocalNodes(nil, value)
	if err != nil {
		return err
	}
	names := map[string]bool{"DIRECT": true, "REJECT": true, "GLOBAL": true, "PASS": true, "REJECT-DROP": true, "COMPATIBLE": true}
	for _, list := range [][]map[string]any{raw.Proxy, raw.ProxyGroup} {
		for _, x := range list {
			names[str(x["name"])] = true
		}
	}
	for i, v := range rows {
		x := v.(map[string]any)
		if names[str(x["name"])] {
			return fmt.Errorf("local-proxies[%d] 本地节点与已有节点、策略组或内置策略重名", i)
		}
		raw.Proxy = append(raw.Proxy, maps.Clone(x))
	}
	return nil
}
