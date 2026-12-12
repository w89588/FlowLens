package engine

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"regexp"
	"strings"
	"unicode/utf8"

	"github.com/metacubex/mihomo/config"
	"go.yaml.in/yaml/v3"
)

const profileFileLimit = 8 << 20

var yamlErrorLine = regexp.MustCompile(`^yaml: line ([1-9][0-9]{0,7}):`)

// Import accepts only document contents. There is no client-supplied file
// path, URL fetch, subscription schedule or access to the active overrides.
func profileDocument(r libraryRequest) (Profile, error) {
	if (r.Format != "yaml" && r.Format != "json") || r.URL != "" || r.ID != "" || r.Auto {
		return Profile{}, errors.New("请选择本地 YAML 或 JSON 配置文件")
	}
	if len(r.YAML) > profileFileLimit {
		return Profile{}, errors.New("配置文件超过 8 MiB")
	}
	source := strings.TrimPrefix(r.YAML, "\ufeff")
	if strings.TrimSpace(source) == "" {
		return Profile{}, errors.New("所选配置文件为空")
	}
	if !utf8.ValidString(source) || strings.IndexFunc(source, func(v rune) bool { return v < 32 && v != '\n' && v != '\t' && v != '\r' }) >= 0 {
		return Profile{}, errors.New("配置文件需要使用 UTF-8 文本编码")
	}
	if r.Format == "json" && !json.Valid([]byte(source)) {
		return Profile{}, errors.New("JSON 格式错误，请检查引号、逗号与括号")
	}
	d := yaml.NewDecoder(strings.NewReader(source))
	var doc yaml.Node
	if err := d.Decode(&doc); err != nil {
		if m := yamlErrorLine.FindStringSubmatch(err.Error()); m != nil {
			return Profile{}, fmt.Errorf("YAML 第 %s 行附近格式错误，请检查缩进、引号与括号", m[1])
		}
		return Profile{}, errors.New("YAML 格式错误，请检查缩进、引号与括号")
	}
	if len(doc.Content) != 1 || doc.Content[0].Kind != yaml.MappingNode {
		return Profile{}, errors.New("文件应包含一份完整的 Mihomo 配置，不能只提供节点链接或列表")
	}
	if err := d.Decode(&doc); err != io.EOF {
		return Profile{}, errors.New("一个文件只支持一份配置，请检查多余的 YAML 文档或尾部内容")
	}
	return Profile{YAML: source}, nil
}

// Return counts only. The create operation always repeats validation and runs
// the normal Mihomo compiler before committing a new, inactive library entry.
func inspectProfileDocument(r libraryRequest) (_ map[string]any, err error) {
	defer func() {
		if recover() != nil {
			err = errors.New("YAML 格式或字段类型错误，请检查分流模式、缩进及重复字段")
		}
	}()
	p, err := profileDocument(r)
	if err != nil {
		return nil, err
	}
	raw, err := rawProfile(p)
	if err != nil {
		return nil, err
	}
	for _, defs := range []map[string]map[string]any{raw.ProxyProvider, raw.RuleProvider} {
		for _, def := range defs {
			if str(def["type"]) == "file" {
				if err = validateLibraryProfile(p); err != nil {
					return nil, err
				}
				return profileFileSummary(raw), nil
			}
		}
	}
	return profileFileSummary(raw), nil
}

func profileFileSummary(raw *config.RawConfig) map[string]any {
	return map[string]any{"mode": raw.Mode.String(), "nodes": len(raw.Proxy), "groups": len(raw.ProxyGroup), "rules": len(raw.Rule),
		"providers": len(raw.ProxyProvider) + len(raw.RuleProvider)}
}
