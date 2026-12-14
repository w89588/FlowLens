package engine

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	P "github.com/metacubex/mihomo/constant/provider"
)

const providerCacheHeader = "FLOWLENS-RESOURCE\x01"
const maxLocalProvider = 64 << 20

// Only change the parser's working copy. Provider paths in the retained source
// never become writable destinations. The key separates profiles, kinds,
// headers, URLs, provider identity and changes of source.
func scopeProviderPaths(raw *config.RawConfig, profileID string) error {
	// Upstream uses the entire request URL as a plaintext ETag database key.
	// Our provider cache already validates and binds a sealed copy by source.
	raw.ETagSupport = false
	for kind, providers := range map[string]map[string]map[string]any{"proxies": raw.ProxyProvider, "rules": raw.RuleProvider} {
		for name, p := range providers {
			if str(p["type"]) != "http" {
				continue
			}
			data, err := json.Marshal([]any{profileID, kind, name, p})
			if err != nil {
				return errors.New("提供器配置格式错误")
			}
			p["path"] = fmt.Sprintf("provider-cache/%x.bin", sha256.Sum256(data))
		}
	}
	return nil
}

func readLocalProvider(path string, limit int64) ([]byte, error) {
	// Confine the source to an ordinary local file in Mihomo's private home.
	// Android's upstream safe-path check alone does not restrict absolute paths.
	rel, err := filepath.Rel(C.Path.HomeDir(), path)
	if err != nil || !filepath.IsLocal(rel) {
		return nil, errors.New("文件位置不受支持")
	}
	root, err := os.OpenRoot(C.Path.HomeDir())
	if err != nil {
		return nil, err
	}
	defer root.Close()
	info, err := root.Stat(rel)
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > limit {
		return nil, errors.New("依赖文件缺失、为空或过大")
	}
	f, err := root.Open(rel)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil || int64(len(b)) != info.Size() {
		return nil, errors.New("读取依赖文件失败")
	}
	return b, nil
}

func readProviderCache(path string) ([]byte, error) {
	data, err := readLocalProvider(path, maxLocalProvider+(1<<20))
	if err != nil {
		return nil, err
	}
	invalid := errors.New("提供器缓存无效")
	header := providerCacheHeader
	if legacy := "PROCS-RESOURCE\x01"; bytes.HasPrefix(data, []byte(legacy)) {
		header = legacy
	}
	if !bytes.HasPrefix(data, []byte(header)) {
		return nil, invalid
	}
	plain, err := localCrypt(data[len(header):], false)
	binding := []byte(filepath.Base(path) + "\n")
	if err != nil || !bytes.HasPrefix(plain, binding) {
		return nil, invalid
	}
	return plain[len(binding):], nil
}

func writeProviderCache(path string, b []byte) error {
	if len(b) == 0 || len(b) > maxLocalProvider {
		return errors.New("提供器内容为空或超过 64 MiB")
	}
	plain := append([]byte(filepath.Base(path)+"\n"), b...)
	defer clear(plain)
	encrypted, err := localCrypt(plain, true)
	if err != nil || len(encrypted) == 0 {
		return errors.New("提供器缓存加密失败")
	}
	dir := filepath.Dir(path)
	if err = os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	file, err := os.CreateTemp(dir, ".provider-")
	if err != nil {
		return err
	}
	tmp := file.Name()
	defer os.Remove(tmp)
	_, err = file.Write(append([]byte(providerCacheHeader), encrypted...))
	closeErr := file.Close()
	if err != nil || closeErr != nil {
		return errors.New("无法写入提供器缓存")
	}
	return os.Rename(tmp, path)
}

type managedProvider interface {
	Vehicle() P.Vehicle
	SetCacheStorage(func(string) ([]byte, error), func(string, []byte) error)
	CheckContent([]byte) (any, error)
}

func checkProviders(cfg *config.Config) error {
	check := func(p P.Provider, kind string) error {
		if p.VehicleType() != P.File && p.VehicleType() != P.HTTP {
			return nil
		}
		storage, ok := p.(managedProvider)
		if !ok {
			return errors.New("提供器不支持安全缓存")
		}
		v := storage.Vehicle()
		if p.VehicleType() == P.HTTP {
			if filepath.Dir(v.Path()) != filepath.Join(C.Path.HomeDir(), "provider-cache") {
				return errors.New("提供器缓存位置无效")
			}
			storage.SetCacheStorage(readProviderCache, writeProviderCache)
			return nil
		}
		data, err := readLocalProvider(v.Path(), maxLocalProvider)
		if err != nil {
			return fmt.Errorf("%s依赖文件缺失、不可读或超过 64 MiB。单文件导入不会复制附属文件，请改用内联内容或 HTTPS 来源", kind)
		}
		parsed, err := storage.CheckContent(data)
		empty := false
		switch rows := parsed.(type) {
		case []C.Proxy:
			empty = len(rows) == 0
		case interface{ Count() int }:
			empty = rows.Count() == 0
		}
		if err != nil || empty {
			return fmt.Errorf("%s依赖文件无有效条目，请检查类型和内容", kind)
		}
		return nil
	}
	for _, p := range cfg.Providers {
		if err := check(p, "节点提供器"); err != nil {
			return err
		}
	}
	for _, p := range cfg.RuleProviders {
		if err := check(p, "规则集"); err != nil {
			return err
		}
	}
	return nil
}

// Mihomo substitutes COMPATIBLE (direct) after an empty filter. Retain an
// explicit empty-fallback or explicit COMPATIBLE member, but never silently
// allow the implicit direct route. Uninitialized sources are checked later.
func validateGroupMembers(cfg *config.Config, raw *config.RawConfig, loaded bool) error {
groups:
	for i, row := range raw.ProxyGroup {
		proxy := cfg.Proxies[str(row["name"])]
		if proxy == nil || str(row["empty-fallback"]) != "" {
			continue
		}
		group, ok := proxy.Adapter().(outboundgroup.ProxyGroup)
		if !ok {
			continue
		}
		if !loaded {
			for _, pd := range group.Providers() {
				if pd.VehicleType() == P.HTTP || pd.VehicleType() == P.File {
					continue groups
				}
			}
		}
		members := group.Proxies()
		if len(members) == 1 && members[0].Type() == C.Compatible {
			explicit, _ := stringList(row["proxies"])
			if !slices.Contains(explicit, "COMPATIBLE") {
				return fmt.Errorf("proxy-groups[%d] 过滤后没有可用节点。请检查筛选条件、节点来源或指定空组回退策略", i)
			}
		}
	}
	return nil
}

func providerLoadError(cfg *config.Config, profile Profile) error {
	for _, p := range cfg.Providers {
		if (p.VehicleType() == P.HTTP || p.VehicleType() == P.File) && p.Count() == 0 {
			return errors.New("节点提供器加载失败且没有可用节点")
		}
	}
	for _, p := range cfg.RuleProviders {
		if (p.VehicleType() == P.HTTP || p.VehicleType() == P.File) && p.Count() == 0 {
			return errors.New("规则集提供器加载失败且没有可用规则")
		}
	}
	raw, err := rawProfile(profile)
	if err != nil {
		return err
	}
	return validateGroupMembers(cfg, raw, true)
}
