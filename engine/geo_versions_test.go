package engine

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/component/geodata/router"
	C "github.com/metacubex/mihomo/constant"
	"google.golang.org/protobuf/proto"
)

// A closed transport with no network fallback. Keep the real API paths and
// serialized index, but serve only the bytes provided by the test.
type geoFixture struct {
	responses map[string][]byte
	calls     map[string]int
}

func (f *geoFixture) RoundTrip(req *http.Request) (*http.Response, error) {
	address := req.URL.String()
	b, ok := f.responses[address]
	if !ok || req.Method != "GET" || req.Header.Get("User-Agent") == "" {
		return nil, fmt.Errorf("unexpected fixture request %s", address)
	}
	f.calls[address]++
	return &http.Response{StatusCode: 200, Header: http.Header{}, Request: req, Body: io.NopCloser(bytes.NewReader(b)), ContentLength: int64(len(b))}, nil
}

func newGeoFixture(t *testing.T, seed byte) *geoFixture {
	t.Helper()
	f := &geoFixture{responses: map[string][]byte{}, calls: map[string]int{}}
	var assets []map[string]any
	for name, path := range geoPaths() {
		var data []byte
		var err error
		switch name {
		case "GEOIP.dat":
			data, err = proto.Marshal(&router.GeoIPList{Entry: []*router.GeoIP{{CountryCode: "CN", Cidr: []*router.CIDR{{Ip: []byte{192, 0, 2, seed}, Prefix: 32}}}}})
		case "GEOSITE.dat":
			data, err = proto.Marshal(&router.GeoSiteList{Entry: []*router.GeoSite{{CountryCode: "CN", Domain: []*router.Domain{{Value: fmt.Sprintf("v%d.test", seed)}}}}})
		default:
			// Use the packaged MaxMind datasets without opening a live MMDB
			// slot. Loader validation closes its local mapping immediately.
			data, err = os.ReadFile(path)
		}
		if err != nil {
			t.Fatal(err)
		}
		upstream := geoNames[name]
		f.responses[geoSource+upstream] = data
		assets = append(assets, map[string]any{"name": upstream, "size": len(data), "digest": "sha256:" + geoDigest(data)})
	}
	index, err := json.Marshal(map[string]any{"published_at": fmt.Sprintf("2026-01-%02dT01:02:03Z", seed), "assets": assets})
	if err != nil {
		t.Fatal(err)
	}
	f.responses[geoIndex] = index
	return f
}

func offlineGeoHome(t *testing.T) string {
	t.Helper()
	// Mihomo path discovery mutates all three case-preserving aliases.
	old, ip, site, asn := C.Path.HomeDir(), C.GeoipName, C.GeositeName, C.ASNName
	home := t.TempDir()
	C.SetHomeDir(home)
	C.GeoipName, C.GeositeName, C.ASNName = "GeoIP.dat", "GeoSite.dat", "ASN.mmdb"
	t.Cleanup(func() {
		C.SetHomeDir(old)
		C.GeoipName, C.GeositeName, C.ASNName = ip, site, asn
	})
	for _, path := range geoPaths() {
		if filepath.Clean(filepath.Dir(path)) != home {
			t.Fatal("geo file outside isolated test home")
		}
	}
	if err := prepareGeodata(); err != nil {
		t.Fatal(err)
	}
	return home
}

func checkGeoFiles(t *testing.T, release geoRelease) {
	t.Helper()
	for name, path := range geoPaths() {
		expected := release.Hash[name]
		if release.Key == "" {
			digest, err := bundledGeo.ReadFile("geodata/" + name + ".gz.sha256")
			if err != nil {
				t.Fatal(err)
			}
			expected = strings.TrimSpace(string(digest))
		}
		data, err := os.ReadFile(path)
		if err != nil || geoDigest(data) != expected {
			t.Fatalf("mixed or corrupt generation for %s (read error %v)", name, err)
		}
	}
}

func TestGeoVersionDownloadAndRollback(t *testing.T) {
	home := offlineGeoHome(t)
	restart := func() *Engine {
		t.Helper()
		e := &Engine{home: home}
		if err := e.initGeo(); err != nil {
			t.Fatal(err)
		}
		checkGeoFiles(t, e.geo.cfg.Active)
		if e.geo.cfg.Pending != nil {
			t.Fatal("pending release not consumed on startup")
		}
		return e
	}
	e := restart()
	post := func(action string, code int) {
		t.Helper()
		body, _ := json.Marshal(map[string]any{"action": action, "enabled": true})
		w := httptest.NewRecorder()
		e.dispatch(w, httptest.NewRequest("POST", "/flowlens/geo", bytes.NewReader(body)), false)
		if w.Code != code {
			t.Fatalf("geo %s returned %d: %s", action, w.Code, w.Body.String())
		}
	}
	stage := func(seed byte) geoRelease {
		t.Helper()
		f := newGeoFixture(t, seed)
		old := e.geo.cfg.Active
		client := &http.Client{Transport: f}
		v, err := e.fetchGeo(context.Background(), client, old.Key)
		if err != nil || !validDigest(v.Key) || v.Key == old.Key || len(v.Hash) != 4 {
			t.Fatalf("invalid update: %v", err)
		}
		for address := range f.responses {
			if f.calls[address] != 1 {
				t.Fatalf("unexpected requests to %s: %d", address, f.calls[address])
			}
		}
		if _, err = e.fetchGeo(context.Background(), client, v.Key); err != nil {
			t.Fatal(err)
		}
		if f.calls[geoIndex] != 2 {
			t.Fatal("active release check skipped the index")
		}
		for _, asset := range geoNames {
			if f.calls[geoSource+asset] != 1 {
				t.Fatal("re-downloaded a current release")
			}
		}
		// Persist the same pending record the background updater writes,
		// without creating a production transport or launching a network job.
		e.geo.cfg.Pending = &v
		if err = e.storePreference("geo-releases.json", e.geo.cfg); err != nil {
			t.Fatal(err)
		}
		checkGeoFiles(t, old)
		return v
	}
	post("previous", 400)
	post("auto", 200)
	one := stage(1)
	e = restart()
	if e.geo.cfg.Active.Key != one.Key || e.geo.cfg.Previous == nil || e.geo.cfg.Previous.Key != "" || !e.geo.cfg.Auto {
		t.Fatal("first update was not activated over bundled data")
	}
	two := stage(2)
	e = restart()
	if e.geo.cfg.Active.Key != two.Key || e.geo.cfg.Previous == nil || e.geo.cfg.Previous.Key != one.Key {
		t.Fatal("second update lost prior generation")
	}
	post("previous", 200)
	checkGeoFiles(t, two)
	if e.geo.cfg.Auto || e.geo.cfg.Pending == nil || e.geo.cfg.Pending.Key != one.Key {
		t.Fatal("rollback was not deferred or did not disable automatic updates")
	}
	e = restart()
	if e.geo.cfg.Active.Key != one.Key || e.geo.cfg.Previous == nil || e.geo.cfg.Previous.Key != two.Key {
		t.Fatal("version rollback failed")
	}
	post("bundled", 200)
	post("cancel", 200)
	e = restart()
	if e.geo.cfg.Active.Key != one.Key {
		t.Fatal("cancelled rollback changed active data")
	}
	post("bundled", 200)
	checkGeoFiles(t, one)
	e = restart()
	if e.geo.cfg.Active.Key != "" || e.geo.cfg.Previous == nil || e.geo.cfg.Previous.Key != one.Key {
		t.Fatal("bundled rollback failed")
	}
	post("previous", 200)
	e = restart()
	if e.geo.cfg.Active.Key != one.Key {
		t.Fatal("could not restore a release after switching to bundled data")
	}
}

func TestGeoVersionRejectCorruption(t *testing.T) {
	home := offlineGeoHome(t)
	e := &Engine{home: home}
	f := newGeoFixture(t, 3)
	fetch := func() (geoRelease, error) { return e.fetchGeo(context.Background(), &http.Client{Transport: f}, "") }
	index := f.responses[geoIndex]
	f.responses[geoIndex] = bytes.ReplaceAll(index, []byte("sha256:"), []byte("unknown:"))
	if _, err := fetch(); err == nil || !strings.Contains(err.Error(), "校验值") || len(f.calls) != 1 {
		t.Fatal("did not reject missing SHA-256 before downloading")
	}
	f.responses[geoIndex] = index
	path := geoSource + geoNames["GEOIP.dat"]
	f.responses[path][0] ^= 1
	if _, err := fetch(); err == nil || !strings.Contains(err.Error(), "下载文件校验失败") {
		t.Fatal("accepted payload with wrong SHA-256")
	}
	checkGeoFiles(t, geoRelease{})
	f.responses[path][0] ^= 1
	active, err := fetch()
	if err != nil {
		t.Fatal(err)
	}
	if err = e.activateGeo(active); err != nil {
		t.Fatal(err)
	}
	f = newGeoFixture(t, 4)
	pending, err := fetch()
	if err != nil {
		t.Fatal(err)
	}
	corrupt := func(v geoRelease, name string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(e.geoDir(v.Key), name), []byte("broken"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	recoverFrom := func(cfg geoConfig, expected geoRelease) {
		t.Helper()
		if err := e.storePreference("geo-releases.json", cfg); err != nil {
			t.Fatal(err)
		}
		fresh := &Engine{home: home}
		if err := fresh.initGeo(); err != nil {
			t.Fatal(err)
		}
		if fresh.geo.cfg.Active.Key != expected.Key || fresh.geo.cfg.Pending != nil || fresh.geo.cfg.Message == "" {
			t.Fatal("unexpected recovery state")
		}
		checkGeoFiles(t, expected)
	}
	corrupt(pending, "GEOSITE.dat")
	recoverFrom(geoConfig{Active: active, Pending: &pending}, active)
	recoverFrom(geoConfig{Active: pending, Previous: &active}, active)
	corrupt(active, "GEOIP.dat")
	recoverFrom(geoConfig{Active: pending, Previous: &active}, geoRelease{})
}
