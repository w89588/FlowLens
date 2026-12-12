package engine

import (
	"errors"
	"net"
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

// These types intentionally have no general-purpose headers, body, parameter
// map, source flow id or response. The workspace API rejects unknown fields.
type requestBook struct {
	Requests     []requestTemplate    `json:"requests"`
	Environments []requestEnvironment `json:"environments"`
}

type requestTemplate struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Group  string `json:"group"`
	Method string `json:"method"`
	URL    string `json:"url"`
}

type requestEnvironment struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	BaseURL  string `json:"baseUrl"`
	Version  string `json:"version"`
	Locale   string `json:"locale"`
	Page     string `json:"page"`
	PageSize string `json:"pageSize"`
}

var (
	bookLabel      = regexp.MustCompile(`^[\pL\pN _.-]{1,40}$`)
	secretMarker   = regexp.MustCompile(`(?i)password|passwd|secret|token|bearer|authorization|cookie|credential|privatekey|apikey|accesskey|sessionid|signature|密钥|口令|密码|令牌|凭据|[a-z0-9]{24}|[0-9]{8}`)
	bookVersion    = regexp.MustCompile(`^v?[0-9]{1,3}(\.[0-9]{1,3}){0,2}$`)
	bookLocale     = regexp.MustCompile(`^[a-z]{2}(-[A-Za-z]{2,4})?$`)
	bookNumber     = regexp.MustCompile(`^[0-9]{1,6}$`)
	bookSegment    = regexp.MustCompile(`^([a-zA-Z][a-zA-Z0-9_-]{0,31}|[0-9]{1,6})$`)
	bookDomain     = regexp.MustCompile(`^[A-Za-z0-9]([a-zA-Z0-9-]{0,61}[A-Za-z0-9])?$`)
	errBookLabel   = errors.New("名称和分组可用 1 至 40 个文字、数字、空格或 _.-，请勿填写凭据或个人信息")
	errBookURL     = errors.New("仅允许 HTTP(S) 站点、普通路径和非敏感分页与语言参数。请移除账号、令牌、片段或编码内容")
	errBookMissing = errors.New("记录已变更，请刷新后重试")
)

func looksSecret(value string) bool {
	value = strings.NewReplacer("-", "", "_", "", ".", "", " ", "").Replace(value)
	return secretMarker.MatchString(value)
}
func validBookLabel(s string) bool {
	return s == strings.TrimSpace(s) && bookLabel.MatchString(s) && !looksSecret(s)
}
func validBookOrigin(origin string) bool {
	if len(origin) > 300 || strings.ContainsAny(origin, "{}@?#%\\") || strings.HasSuffix(origin, ":") {
		return false
	}
	u, err := url.Parse(origin)
	if err != nil || u.User != nil || u.Hostname() == "" || u.Path != "" || u.Opaque != "" || (u.Scheme != "https" && u.Scheme != "http") || u.Scheme+"://"+u.Host != origin {
		return false
	}
	if port := u.Port(); port != "" {
		n, err := strconv.Atoi(port)
		if err != nil || n < 1 || n > 65535 {
			return false
		}
	}
	host := u.Hostname()
	if net.ParseIP(host) != nil {
		return true
	}
	if len(host) > 253 || strings.ContainsAny(u.Host, "[]") {
		return false
	}
	for _, label := range strings.Split(host, ".") {
		if !bookDomain.MatchString(label) || looksSecret(label) {
			return false
		}
	}
	return true
}
func (x requestEnvironment) validate() error {
	if !validBookLabel(x.Name) {
		return errBookLabel
	}
	if !validBookOrigin(x.BaseURL) {
		return errors.New("基础地址只填写协议、主机和可选端口，不含路径、账号或参数")
	}
	if !bookVersion.MatchString(x.Version) || !bookLocale.MatchString(x.Locale) || !bookNumber.MatchString(x.Page) || !bookNumber.MatchString(x.PageSize) {
		return errors.New("请使用 v1、zh-CN 等版本和语言格式，分页参数限 1 至 6 位数字")
	}
	return nil
}

// Validate the grammar before substitution. Variables cannot inject an
// authority, a path separator, a new query key or another placeholder.
func (r requestTemplate) expand(env *requestEnvironment) (string, error) {
	switch r.Method {
	case "GET", "HEAD", "OPTIONS", "POST", "PUT", "PATCH", "DELETE":
	default:
		return "", errors.New("请选择支持的 HTTP 方法")
	}
	if !validBookLabel(r.Name) || !validBookLabel(r.Group) {
		return "", errBookLabel
	}
	if len(r.URL) > 1024 || strings.ContainsAny(r.URL, "#%@\\") {
		return "", errBookURL
	}
	base, query, hasQuery := strings.Cut(r.URL, "?")
	path := ""
	if strings.HasPrefix(base, "{{baseUrl}}") {
		path = strings.TrimPrefix(base, "{{baseUrl}}")
		if path != "" && !strings.HasPrefix(path, "/") {
			return "", errBookURL
		}
	} else {
		_, rest, ok := strings.Cut(base, "://")
		if !ok {
			return "", errBookURL
		}
		if i := strings.IndexByte(rest, '/'); i >= 0 {
			path = rest[i:]
		}
		if !validBookOrigin(strings.TrimSuffix(base, path)) {
			return "", errBookURL
		}
	}
	for _, segment := range strings.Split(strings.Trim(path, "/"), "/") {
		if segment == "" || segment == "{{version}}" {
			continue
		}
		if !bookSegment.MatchString(segment) || looksSecret(segment) {
			return "", errBookURL
		}
	}
	if strings.Contains(path, "//") {
		return "", errBookURL
	}
	if hasQuery {
		seen := map[string]bool{}
		for _, field := range strings.Split(query, "&") {
			key, value, ok := strings.Cut(field, "=")
			if !ok || seen[key] {
				return "", errBookURL
			}
			seen[key] = true
			switch key {
			case "lang", "locale":
				if value != "{{locale}}" && !bookLocale.MatchString(value) {
					return "", errBookURL
				}
			case "page", "pageSize", "size", "offset", "limit":
				if value != "{{page}}" && value != "{{pageSize}}" && !bookNumber.MatchString(value) {
					return "", errBookURL
				}
			default:
				return "", errBookURL
			}
		}
	}
	if env == nil {
		if strings.Contains(r.URL, "{{") {
			return "", errors.New("请先选择一个调试环境")
		}
		return r.URL, nil
	}
	if err := env.validate(); err != nil {
		return "", err
	}
	return strings.NewReplacer("{{baseUrl}}", env.BaseURL, "{{version}}", env.Version, "{{locale}}", env.Locale, "{{page}}", env.Page, "{{pageSize}}", env.PageSize).Replace(r.URL), nil
}

func checkRequestTemplate(r requestTemplate) error {
	_, err := r.expand(&requestEnvironment{Name: "校验", BaseURL: "https://example.invalid", Version: "v1", Locale: "zh-CN", Page: "1", PageSize: "10"})
	return err
}

// The caller holds captureWorkspace.mu. Only replace the in-memory value
// after the encrypted settings write succeeds. This code performs no HTTP.
func (e *Engine) requestBookCommand(q workspaceRequest, settings captureSettings) (any, error) {
	if e.captureWorkspace.unreadable {
		return nil, errors.New("工作台设置无法解密，未改动原文件")
	}
	b := settings.Book
	b.Requests = slices.Clone(b.Requests)
	b.Environments = slices.Clone(b.Environments)
	ri := slices.IndexFunc(b.Requests, func(r requestTemplate) bool { return r.ID == q.ID && q.ID != "" })
	ei := slices.IndexFunc(b.Environments, func(x requestEnvironment) bool { return x.ID == q.EnvironmentID && q.EnvironmentID != "" })
	switch q.Action {
	case "collections":
	case "request-preview":
		if ri < 0 {
			return nil, errBookMissing
		}
		var env *requestEnvironment
		if q.EnvironmentID != "" {
			if ei < 0 {
				return nil, errBookMissing
			}
			env = &b.Environments[ei]
		}
		r := b.Requests[ri]
		target, err := r.expand(env)
		if err != nil {
			return nil, err
		}
		return map[string]string{"url": target, "method": r.Method}, nil
	case "request-delete":
		if ri < 0 {
			return nil, errBookMissing
		}
		b.Requests = slices.Delete(b.Requests, ri, ri+1)
	case "env-delete":
		if ei < 0 {
			return nil, errBookMissing
		}
		b.Environments = slices.Delete(b.Environments, ei, ei+1)
	case "request-save":
		if q.Template == nil {
			return nil, errors.New("缺少请求模板")
		}
		r := *q.Template
		if err := checkRequestTemplate(r); err != nil {
			return nil, err
		}
		for _, old := range b.Requests {
			if old.ID != q.ID && old.Name == r.Name && old.Group == r.Group {
				return nil, errors.New("该分组已有同名请求")
			}
		}
		if q.ID == "" {
			if len(b.Requests) >= 200 {
				return nil, errors.New("最多保存 200 条请求模板")
			}
			r.ID = token()[:24]
			b.Requests = append(b.Requests, r)
		} else if ri >= 0 {
			r.ID = q.ID
			b.Requests[ri] = r
		} else {
			return nil, errBookMissing
		}
	case "env-save":
		if q.Environment == nil {
			return nil, errors.New("缺少环境设置")
		}
		x := *q.Environment
		x.BaseURL = strings.TrimSuffix(x.BaseURL, "/")
		if err := x.validate(); err != nil {
			return nil, err
		}
		for _, old := range b.Environments {
			if old.ID != q.EnvironmentID && old.Name == x.Name {
				return nil, errors.New("已有同名环境")
			}
		}
		if q.EnvironmentID == "" {
			if len(b.Environments) >= 24 {
				return nil, errors.New("最多保存 24 个调试环境")
			}
			x.ID = token()[:24]
			b.Environments = append(b.Environments, x)
		} else if ei >= 0 {
			x.ID = q.EnvironmentID
			b.Environments[ei] = x
		} else {
			return nil, errBookMissing
		}
	default:
		return nil, errors.New("未知操作")
	}
	if q.Action != "collections" {
		settings.Book = b
		if err := e.saveCaptureSettings(settings); err != nil {
			return nil, err
		}
	}
	return b, nil
}
