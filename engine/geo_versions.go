package engine

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mihomo/component/geodata"
	_ "github.com/metacubex/mihomo/component/geodata/standard"
	"github.com/metacubex/mihomo/component/mmdb"
	C "github.com/metacubex/mihomo/constant"
)

var geoNames = map[string]string{"GEOIP.dat": "geoip.dat", "GEOSITE.dat": "geosite.dat", "GEOIP.metadb": "geoip.metadb", "ASN.mmdb": "GeoLite2-ASN.mmdb"}

const geoSource = "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/"
const geoIndex = "https://api.github.com/repos/MetaCubeX/meta-rules-dat/releases/latest"

type geoRelease struct {
	Date string            `json:"date"`
	Key  string            `json:"key"`
	Hash map[string]string `json:"hash"`
}
type geoConfig struct {
	Active   geoRelease  `json:"active"`
	Pending  *geoRelease `json:"pending,omitempty"`
	Previous *geoRelease `json:"previous,omitempty"`
	Auto     bool        `json:"auto"`
	Last     int64       `json:"last"`
	Message  string      `json:"message,omitempty"`
}
type geoStatus struct {
	mu   sync.Mutex
	cfg  geoConfig
	busy bool
}

func geoDigest(b []byte) string            { return fmt.Sprintf("%x", sha256.Sum256(b)) }
func validDigest(s string) bool            { _, err := hex.DecodeString(s); return len(s) == 64 && err == nil }
func (e *Engine) geoDir(key string) string { return filepath.Join(e.home, "geo-releases", key) }
func geoPaths() map[string]string {
	return map[string]string{"GEOIP.dat": C.Path.GeoIP(), "GEOSITE.dat": C.Path.GeoSite(), "GEOIP.metadb": C.Path.MMDB(), "ASN.mmdb": C.Path.ASN()}
}

// Apply an entire verified generation before any reader can mmap an individual
// database. If interrupted, startup repeats this step or restores the previous one.
func (e *Engine) activateGeo(v geoRelease) error {
	if v.Key == "" {
		return prepareGeodata()
	}
	if !validDigest(v.Key) {
		return errors.New("地理数据库版本无效")
	}
	for name, path := range geoPaths() {
		file := filepath.Join(e.geoDir(v.Key), name)
		b, err := os.ReadFile(file)
		if err != nil || geoDigest(b) != v.Hash[name] {
			return errors.New("地理数据库校验失败")
		}
		if old, err := os.ReadFile(path); err == nil && geoDigest(old) == v.Hash[name] {
			continue
		}
		tmp, err := os.CreateTemp(e.home, ".geo-")
		if err != nil {
			return err
		}
		defer os.Remove(tmp.Name())
		_, err = tmp.Write(b)
		if closeErr := tmp.Close(); err != nil {
			return err
		} else if closeErr != nil {
			return closeErr
		}
		if err = os.Rename(tmp.Name(), path); err != nil {
			return err
		}
	}
	return nil
}

func (e *Engine) initGeo() error {
	b, err := os.ReadFile(filepath.Join(e.home, "geo-releases.json"))
	if os.IsNotExist(err) {
		return prepareGeodata()
	}
	if err != nil {
		return err
	}
	cfg := &e.geo.cfg
	if json.Unmarshal(b, cfg) != nil {
		*cfg = geoConfig{Message: "版本记录损坏，已回退内置数据"}
	}
	if cfg.Pending != nil {
		err = e.activateGeo(*cfg.Pending)
		if err == nil {
			previous := cfg.Active
			cfg.Active = *cfg.Pending
			cfg.Previous = &previous
			cfg.Message = "数据已生效"
		} else {
			cfg.Message = "待更新的数据损坏，已保留上一版本"
		}
		cfg.Pending = nil
	} else {
		err = e.activateGeo(cfg.Active)
	}
	if err != nil {
		if e.activateGeo(cfg.Active) != nil {
			if cfg.Previous != nil && e.activateGeo(*cfg.Previous) == nil {
				cfg.Active = *cfg.Previous
				cfg.Previous = nil
			} else {
				if err = prepareGeodata(); err != nil {
					return err
				}
				cfg.Active = geoRelease{}
			}
			cfg.Message = "当前数据不可用，已回退至可用版本"
		}
	}
	return e.storePreference("geo-releases.json", cfg)
}

func geoValidate(name, path string) error {
	if strings.HasSuffix(name, ".dat") {
		loader, err := geodata.GetGeoDataLoader("standard")
		if err != nil {
			return err
		}
		b, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		if name == "GEOIP.dat" {
			_, err = loader.LoadIPByBytes(b, "CN")
		} else {
			_, err = loader.LoadSiteByBytes(b, "CN")
		}
		return err
	}
	if !mmdb.Verify(path) {
		return errors.New("数据库格式错误")
	}
	return nil
}

type releaseAsset struct {
	Name, Digest string
	Size         int64
}
type releaseInfo struct {
	Published string `json:"published_at"`
	Assets    []releaseAsset
}

func readGitHub(ctx context.Context, client *http.Client, url string, max int64) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "FlowLens-Update")
	response, err := client.Do(req)
	if err != nil {
		return nil, errors.New("无法连接 GitHub，请检查网络或稍后再试")
	}
	defer response.Body.Close()
	if response.StatusCode != 200 {
		return nil, fmt.Errorf("更新服务器返回 HTTP %d", response.StatusCode)
	}
	b, err := io.ReadAll(io.LimitReader(response.Body, max+1))
	if err != nil || int64(len(b)) > max {
		return nil, errors.New("下载未完成或超过大小限制")
	}
	return b, nil
}
func (e *Engine) updateClient() *http.Client {
	return &http.Client{Transport: &http.Transport{DialContext: e.maintenanceDial}, Timeout: 120 * time.Second, CheckRedirect: func(r *http.Request, via []*http.Request) error {
		if r.URL.Scheme != "https" || len(via) > 5 {
			return errors.New("更新跳转无效")
		}
		return nil
	}}
}
func (e *Engine) fetchGeo(ctx context.Context, client *http.Client, active string) (geoRelease, error) {
	var v geoRelease
	b, err := readGitHub(ctx, client, geoIndex, 4<<20)
	if err != nil {
		return v, err
	}
	var meta releaseInfo
	if json.Unmarshal(b, &meta) != nil {
		return v, errors.New("更新信息无效")
	}
	v.Date = meta.Published
	v.Hash = map[string]string{}
	sizes := map[string]int64{}
	for name, upstream := range geoNames {
		for _, a := range meta.Assets {
			if a.Name == upstream && a.Size > 0 && a.Size <= 64<<20 && strings.HasPrefix(a.Digest, "sha256:") && validDigest(a.Digest[7:]) {
				v.Hash[name] = a.Digest[7:]
				sizes[name] = a.Size
				break
			}
		}
		if v.Hash[name] == "" {
			return v, errors.New("更新缺少可信校验值：" + name)
		}
	}
	digest, _ := json.Marshal(v.Hash)
	v.Key = geoDigest(digest)
	if active == v.Key {
		return v, nil
	}
	dir := e.geoDir(v.Key)
	if err = os.MkdirAll(dir, 0700); err != nil {
		return v, err
	}
	for name, upstream := range geoNames {
		path := filepath.Join(dir, name)
		if existing, err := os.ReadFile(path); err == nil && geoDigest(existing) == v.Hash[name] && geoValidate(name, path) == nil {
			continue
		}
		data, err := readGitHub(ctx, client, geoSource+upstream, sizes[name])
		if err != nil {
			return v, err
		}
		if int64(len(data)) != sizes[name] || geoDigest(data) != v.Hash[name] {
			return v, errors.New("下载文件校验失败：" + name)
		}
		if err = os.WriteFile(path, data, 0600); err != nil {
			return v, err
		}
		if err = geoValidate(name, path); err != nil {
			return v, fmt.Errorf("%s 格式错误，仍沿用当前版本", name)
		}
	}
	return v, nil
}
func (e *Engine) startGeo(ctx context.Context) {
	e.geo.mu.Lock()
	if e.geo.busy || e.geo.cfg.Pending != nil {
		e.geo.mu.Unlock()
		return
	}
	e.geo.busy = true
	active := e.geo.cfg.Active.Key
	e.geo.mu.Unlock()
	client := e.updateClient()
	defer client.CloseIdleConnections()
	v, err := e.fetchGeo(ctx, client, active)
	e.logAction("/flowlens/geo", err)
	e.geo.mu.Lock()
	defer e.geo.mu.Unlock()
	e.geo.busy = false
	cfg := e.geo.cfg
	cfg.Last = time.Now().Unix()
	if err != nil {
		cfg.Message = err.Error()
	} else if v.Key == active {
		cfg.Message = "当前已是最新版本"
	} else {
		cfg.Pending = &v
		cfg.Message = "下载并校验完成，下次启动内核后生效"
	}
	if e.storePreference("geo-releases.json", cfg) != nil {
		e.geo.cfg.Message = "无法写入更新记录"
		return
	}
	e.geo.cfg = cfg
	e.pruneGeo()
}
func (e *Engine) pruneGeo() {
	cfg := e.geo.cfg
	entries, _ := os.ReadDir(filepath.Join(e.home, "geo-releases"))
	for _, item := range entries {
		k := item.Name()
		if !item.IsDir() || !validDigest(k) || k == cfg.Active.Key || cfg.Pending != nil && k == cfg.Pending.Key || cfg.Previous != nil && k == cfg.Previous.Key {
			continue
		}
		for name := range geoNames {
			_ = os.Remove(filepath.Join(e.geoDir(k), name))
		}
		_ = os.Remove(e.geoDir(k))
	}
}
func (e *Engine) autoGeo(ctx context.Context) {
	tick := time.NewTicker(time.Hour)
	defer tick.Stop()
	for {
		e.geo.mu.Lock()
		due := e.geo.cfg.Auto && time.Since(time.Unix(e.geo.cfg.Last, 0)) >= 24*time.Hour
		e.geo.mu.Unlock()
		if due {
			e.startGeo(ctx)
		}
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
		}
	}
}
func (e *Engine) geoAPI(w http.ResponseWriter, r *http.Request) {
	e.geo.mu.Lock()
	defer e.geo.mu.Unlock()
	cfg := e.geo.cfg
	if r.Method == "POST" {
		var cmd struct {
			Action  string
			Enabled bool
		}
		if json.NewDecoder(r.Body).Decode(&cmd) != nil || e.geo.busy {
			send(w, nil, errors.New("请求无效或正在更新，请稍后重试"))
			return
		}
		switch cmd.Action {
		case "auto":
			cfg.Auto = cmd.Enabled
		case "bundled":
			cfg.Pending = &geoRelease{}
			cfg.Auto = false
		case "previous":
			if cfg.Previous == nil {
				send(w, nil, errors.New("没有上一版本"))
				return
			}
			cfg.Pending = cfg.Previous
			cfg.Auto = false
		case "cancel":
			cfg.Pending = nil
			cfg.Message = "已取消待切换版本"
		case "update":
			if cfg.Pending != nil {
				send(w, nil, errors.New("请先重启内核或取消待切换版本"))
				return
			}
			go e.startGeo(e.lifecycle)
			send(w, map[string]any{"config": cfg, "busy": true}, nil)
			return
		default:
			send(w, nil, errors.New("未知地理库操作"))
			return
		}
		err := e.storePreference("geo-releases.json", cfg)
		e.logAction("/flowlens/geo", err)
		if err != nil {
			send(w, nil, err)
			return
		}
		e.geo.cfg = cfg
	} else if r.Method != "GET" {
		http.Error(w, "GET / POST", 405)
		return
	}
	send(w, map[string]any{"config": cfg, "busy": e.geo.busy}, nil)
}
