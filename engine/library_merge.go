package engine

import (
	"errors"
	"maps"

	"go.yaml.in/yaml/v3"
)

// Keep ordered DNS policies, anchors, rules and all primary local edits. Only
// import the second profile's effective nodes and proxy providers. Alias keys
// and YAML merges are materialized when their lists cannot be appended in place.
func mergeProfiles(primary, extra Profile) (Profile, error) {
	a, err := rawProfile(primary)
	if err != nil {
		return Profile{}, err
	}
	b, err := rawProfile(extra)
	if err != nil {
		return Profile{}, err
	}
	seen := map[string]any{}
	for _, p := range a.Proxy {
		seen[str(p["name"])] = p
	}
	for _, g := range a.ProxyGroup {
		seen[str(g["name"])] = nil
	}
	var added []map[string]any
	for _, p := range b.Proxy {
		name := str(p["name"])
		if other, ok := seen[name]; ok {
			if !sameValue(p, other) {
				return Profile{}, errors.New("节点或策略组重名且内容不同，请先改名")
			}
			continue
		}
		added = append(added, p)
	}
	providers := map[string]map[string]any{}
	for name, p := range b.ProxyProvider {
		if other, ok := a.ProxyProvider[name]; ok {
			if !sameValue(p, other) {
				return Profile{}, errors.New("节点提供方重名且内容不同，请先改名")
			}
			continue
		}
		providers[name] = p
	}
	if len(added) == 0 && len(providers) == 0 {
		return Profile{}, errors.New("另一份配置没有可追加的新节点或节点提供方")
	}
	// Raw primary excludes local additions, which stay in its override layer.
	plain, err := rawProfile(Profile{YAML: primary.YAML})
	if err != nil {
		return Profile{}, err
	}
	var doc yaml.Node
	problem := errors.New("无法合并 YAML，请检查节点和提供方的引用")
	if yaml.Unmarshal([]byte(primary.YAML), &doc) != nil || len(doc.Content) == 0 || doc.Content[0].Kind != yaml.MappingNode {
		return Profile{}, problem
	}
	root := doc.Content[0]
	appendField := func(key string, more, all any) error {
		var value yaml.Node
		if value.Encode(more) != nil {
			return problem
		}
		for i := 0; i+1 < len(root.Content); i += 2 {
			if root.Content[i].Value != key {
				continue
			}
			field := root.Content[i+1]
			if field.Kind == value.Kind {
				field.Content = append(field.Content, value.Content...)
				return nil
			}
			if value.Encode(all) != nil {
				return problem
			}
			root.Content[i+1] = &value
			return nil
		}
		if value.Encode(all) != nil {
			return problem
		}
		root.Content = append(root.Content, &yaml.Node{Kind: yaml.ScalarNode, Value: key}, &value)
		return nil
	}
	if len(added) > 0 {
		if err := appendField("proxies", added, append(plain.Proxy, added...)); err != nil {
			return Profile{}, err
		}
	}
	if len(providers) > 0 {
		all := maps.Clone(providers)
		maps.Copy(all, plain.ProxyProvider)
		if err := appendField("proxy-providers", providers, all); err != nil {
			return Profile{}, err
		}
	}
	data, err := yaml.Marshal(&doc)
	if err != nil {
		return Profile{}, problem
	}
	primary.YAML = string(data)
	primary.FetchedAt = 0
	primary.URL, primary.Auto, primary.Follow, primary.Usage = "", false, false, nil
	primary.Selections = maps.Clone(primary.Selections)
	return primary, nil
}
