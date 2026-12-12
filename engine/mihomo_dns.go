package engine

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/netip"
	"regexp"
	"strings"
	"time"

	"github.com/metacubex/mihomo/common/orderedmap"
	"github.com/metacubex/mihomo/common/utils"
	"github.com/metacubex/mihomo/config"
	"golang.org/x/net/idna"
)

func dnsPolicyView(d config.RawDNS, endpoints func([]string) []string) []any {
	out := []any{}
	for kv := d.NameServerPolicy.Oldest(); kv != nil; kv = kv.Next() {
		if kv.Value == nil {
			continue
		}
		servers, _ := utils.ToStringSlice(kv.Value)
		out = append(out, map[string]any{"domain": kv.Key, "servers": endpoints(servers)})
	}
	return out
}

func editDNSPolicies(v any, secrets map[string]string) ([]any, error) {
	rows, ok := v.([]any)
	if !ok || len(rows) > 2048 {
		return nil, errors.New("dns.nameserver-policy 应为不超过 2048 项的列表")
	}
	out := make([]any, 0, len(rows))
	seen := map[string]bool{}
	for i, row := range rows {
		item, _ := row.(map[string]any)
		key := strings.TrimSpace(str(item["domain"]))
		servers, ok := stringList(item["servers"])
		if !ok || len(servers) == 0 || key == "" || strings.ContainsAny(key, "@?#&/\\\t\r\n") || seen[strings.ToLower(key)] {
			return nil, fmt.Errorf("dns.nameserver-policy[%d] 域名重复、格式不正确或未填服务器", i)
		}
		seen[strings.ToLower(key)] = true
		values := make([]string, len(servers))
		for j, s := range servers {
			value, err := unmask(strings.TrimSpace(s), secrets)
			if err != nil {
				return nil, err
			}
			if value == "" {
				return nil, fmt.Errorf("dns.nameserver-policy[%d] 服务器不能为空", i)
			}
			values[j] = value
		}
		out = append(out, map[string]any{"domain": key, "servers": values})
	}
	return out, nil
}

func applyDNSPolicies(d *config.RawDNS, v any) error {
	rows, err := editDNSPolicies(v, nil)
	if err != nil {
		return err
	}
	d.NameServerPolicy = orderedmap.New[string, any]()
	for _, row := range rows {
		item := row.(map[string]any)
		d.NameServerPolicy.Set(str(item["domain"]), item["servers"])
	}
	return nil
}

var countryCode = regexp.MustCompile("^[A-Z]{2}$")

func applyFallback(f *config.RawFallbackFilter, v any) error {
	data, ok := v.(map[string]any)
	if !ok {
		return errors.New("dns.fallback-filter 应为备用条件设置")
	}
	for key, value := range data {
		switch key {
		case "geoip":
			b, ok := value.(bool)
			if !ok {
				return errors.New("dns.fallback-filter.geoip 应为开关")
			}
			f.GeoIP = b
		case "geoip-code":
			code := strings.ToUpper(strings.TrimSpace(str(value)))
			if !countryCode.MatchString(code) {
				return errors.New("dns.fallback-filter.geoip-code 请输入两位国家或地区代码")
			}
			f.GeoIPCode = code
		case "ipcidr", "domain", "geosite":
			list, ok := stringList(value)
			if !ok {
				return errors.New("dns.fallback-filter 备用条件应为列表")
			}
			for i, entry := range list {
				if entry == "" || strings.ContainsAny(entry, "@?&/\\ \t\r\n") && key != "ipcidr" {
					return fmt.Errorf("dns.fallback-filter.%s[%d] 请检查匹配内容", key, i)
				}
				if key == "ipcidr" {
					if _, err := netip.ParsePrefix(entry); err != nil {
						return fmt.Errorf("dns.fallback-filter.ipcidr[%d] 网段格式错误", i)
					}
				}
			}
			*map[string]*[]string{"ipcidr": &f.IPCIDR, "domain": &f.Domain, "geosite": &f.GeoSite}[key] = list
		default:
			return errors.New("dns.fallback-filter 不支持该备用条件")
		}
	}
	return nil
}

// Query only the active resolver, and never turn an arbitrary server or URL
// supplied by a client into an outbound request.
func (e *Engine) testDNS(w http.ResponseWriter, r *http.Request) {
	e.queryDNS(w, r, nil)
}

func (e *Engine) queryDNS(w http.ResponseWriter, r *http.Request, lookup healthLookup) {
	if r.Method != http.MethodPost {
		http.Error(w, "POST required", http.StatusMethodNotAllowed)
		return
	}
	var body struct{ Domain string }
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 2048))
	dec.DisallowUnknownFields()
	if dec.Decode(&body) != nil || dec.Decode(&struct{}{}) != io.EOF {
		send(w, nil, errors.New("只需输入一个待解析域名"))
		return
	}
	domain, err := idna.Lookup.ToASCII(strings.TrimSuffix(strings.TrimSpace(body.Domain), "."))
	_, addrErr := netip.ParseAddr(domain)
	if err != nil || addrErr == nil || !basicHost(domain) || !strings.Contains(domain, ".") {
		send(w, nil, errors.New("请填写完整域名，不含协议、端口或路径"))
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 5*time.Second)
	defer cancel()
	if e.lifecycle != nil {
		stop := context.AfterFunc(e.lifecycle, cancel)
		defer stop()
	}
	start := time.Now()
	source := "mihomo"
	if lookup == nil {
		lookup, source = e.activeDNS(domain)
	}
	ips, steps, err := traceDNS(ctx, domain, lookup)
	result := map[string]any{"domain": domain, "answers": ips, "elapsedMs": time.Since(start).Milliseconds(), "source": source, "trace": steps}
	if err != nil || len(ips) == 0 {
		result["answers"] = []string{}
		result["issue"] = "没有解析结果，请检查域名、当前 DNS 设置与网络连接"
		if ctx.Err() != nil {
			result["issue"] = "查询超时或已取消"
		}
	}
	send(w, result, nil)
}
