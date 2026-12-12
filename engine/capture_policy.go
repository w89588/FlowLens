package engine

import (
	"bytes"
	"encoding/json"
	"errors"
	"net"
	"net/netip"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode"

	"github.com/mintfog/sniffy/internal/service"
)

// Archive policies are independent snapshots. Neither native capture scope nor
// subsequent edits to display filters can widen an already approved snapshot.
type archivePolicy struct {
	Mode   string         `json:"mode"`
	Filter displayFilters `json:"filter"`
	MaxMiB int            `json:"maxMiB"`
	Days   int            `json:"days"`
}
type archiveGate struct {
	since  time.Time
	filter displayFilters
	codes  [2][600]bool
}

var methodPattern = regexp.MustCompile(`^[a-z][a-z0-9_-]*$`)
var statusPattern = regexp.MustCompile(`^[1-5](xx|[0-9]{2}(-[1-5][0-9]{2})?)$`)
var archiveHostPattern = regexp.MustCompile(`^[a-z0-9_\pL\pN-]+(\.[a-z0-9_\pL\pN-]+)*$`)

func normalizeArchiveHost(raw string) string {
	s := strings.TrimSuffix(strings.ToLower(strings.TrimSpace(raw)), ".")
	if strings.HasPrefix(s, "[") && strings.HasSuffix(s, "]") {
		s = s[1 : len(s)-1]
	}
	if ip, err := netip.ParseAddr(s); err == nil && ip.Zone() == "" {
		return ip.String()
	}
	if !archiveHostPattern.MatchString(s) {
		return ""
	}
	return s
}
func compileArchivePolicy(p archivePolicy) (*archiveGate, error) {
	if p.Days < 0 || p.Days > 3650 || p.MaxMiB < 0 || p.MaxMiB > 1048576 {
		return nil, errors.New("保留天数应为 0 至 3650，容量应为 0 至 1048576 MiB")
	}
	if p.Mode != "all" && p.Mode != "matched" {
		return nil, errors.New("请选择全部存档或仅保存匹配项")
	}
	if p.Filter == nil {
		p.Filter = displayFilters{}
	}
	encoded, _ := json.Marshal(p.Filter)
	filters, err := parseFilters(bytes.NewReader(encoded))
	if err != nil {
		return nil, err
	}
	g := &archiveGate{since: time.Now(), filter: filters}
	total := 0
	for key, terms := range filters {
		total += len(terms)
		for i, value := range terms {
			term := strings.ToLower(strings.TrimSpace(value))
			switch key {
			case "hosts", "excludeHosts":
				suffix, wildcard := strings.CutPrefix(term, "*.")
				host := normalizeArchiveHost(suffix)
				if host == "" || (wildcard && net.ParseIP(host) != nil) {
					return nil, errors.New("保存策略中的主机名格式错误")
				}
				if wildcard {
					host = "*." + host
				}
				term = host
			case "methods", "excludeMethods":
				if !methodPattern.MatchString(term) {
					return nil, errors.New("保存策略中的请求方法无效")
				}
			case "statuses", "excludeStatuses":
				if !statusPattern.MatchString(term) {
					return nil, errors.New("状态码应为 200、2xx 或 400-499，范围 100 至 599")
				}
				lower, upper, rangeCode := strings.Cut(term, "-")
				if !rangeCode {
					upper = lower
				}
				lo, _ := strconv.Atoi(strings.Replace(lower, "xx", "00", 1))
				hi, _ := strconv.Atoi(strings.Replace(upper, "xx", "99", 1))
				if lo > hi {
					return nil, errors.New("状态码范围的起点不能大于终点")
				}
				side := 0
				if key == "excludeStatuses" {
					side = 1
				}
				for n := lo; n <= hi; n++ {
					g.codes[side][n] = true
				}
			default:
				if strings.IndexFunc(term, unicode.IsControl) >= 0 {
					return nil, errors.New("保存策略不接受控制字符")
				}
			}
			terms[i] = term
		}
	}
	if p.Mode == "matched" && total == 0 {
		return nil, errors.New("仅匹配模式至少需要一条保存条件")
	}
	if p.Mode == "all" {
		g.filter = nil
	}
	return g, nil
}
func (g *archiveGate) match(row service.HTTPSessionDTO) bool {
	if g == nil {
		return false
	}
	f := g.filter
	if len(f) == 0 {
		return true
	}
	if len(f["statuses"])+len(f["excludeStatuses"]) > 0 {
		if row.Response == nil {
			return false
		}
		status := row.Response.Status
		if status < 100 || status > 599 || g.codes[1][status] || len(f["statuses"]) > 0 && !g.codes[0][status] {
			return false
		}
	}
	check := func(key, deny, value string) bool {
		allow, block := f[key], f[deny]
		if len(allow)+len(block) == 0 {
			return true
		}
		value = strings.ToLower(value)
		if value == "" {
			return false
		}
		matches := func(terms []string) bool {
			for _, term := range terms {
				if key == "paths" && strings.Contains(value, term) {
					return true
				}
				if key == "hosts" && strings.HasPrefix(term, "*.") && (value == term[2:] || strings.HasSuffix(value, term[1:])) {
					return true
				}
				if value == term {
					return true
				}
			}
			return false
		}
		return !matches(block) && (len(allow) == 0 || matches(allow))
	}
	if !check("apps", "excludeApps", strings.TrimSpace(row.ProcessName)) || !check("methods", "excludeMethods", row.Request.Method) {
		return false
	}
	if len(f["hosts"])+len(f["excludeHosts"])+len(f["paths"])+len(f["excludePaths"]) == 0 {
		return true
	}
	u, err := url.Parse(row.Request.URL)
	if err != nil {
		return false
	}
	host, path := u.Hostname(), u.Path
	if host == "" {
		h, err := url.Parse("//" + row.Request.Host)
		if err != nil {
			return false
		}
		host = h.Hostname()
	}
	if path == "" && u.Host != "" {
		path = "/"
	}
	if path == "" && row.Request.Path != "" {
		path, _, _ = strings.Cut(row.Request.Path, "?")
		path, err = url.PathUnescape(path)
		if err != nil {
			return false
		}
	}
	return check("hosts", "excludeHosts", normalizeArchiveHost(host)) && check("paths", "excludePaths", path)
}

// Mihomo records the originating process before the HTTP proxy creates the
// outbound connection. Prefer that name to Sniffy's local proxy process.
func (e *Engine) archiveProcess(id, fallback string) string {
	e.history.mu.Lock()
	defer e.history.mu.Unlock()
	for i := len(e.history.entries) - 1; i >= 0; i-- {
		row := &e.history.entries[i]
		if row.Flow == id && strings.TrimSpace(row.Process) != "" {
			return row.Process
		}
	}
	return fallback
}
