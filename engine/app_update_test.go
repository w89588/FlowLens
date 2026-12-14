package engine

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func releaseFixture(tag string, names ...string) []byte {
	var assets []map[string]any
	for i, name := range names {
		assets = append(assets, map[string]any{"name": name, "state": "uploaded", "size": 18, "id": int64(11 + i), "digest": "sha256:" + strings.Repeat("ab", 32), "browser_download_url": "https://untrusted.invalid/not-used"})
	}
	data, _ := json.Marshal(map[string]any{"tag_name": tag, "draft": false, "prerelease": false, "assets": assets})
	return data
}

func TestAppUpdateMetadata(t *testing.T) {
	version := "0.10.0"
	win := "FlowLens-" + version + "-windows-x64-setup.exe"
	apk := "FlowLens-" + version + "-android-arm64.apk"
	testAPK := "FlowLens-" + version + "-android-arm64-test.apk"
	current := appUpdateStatus{Target: "windows-x64", Current: "0.9.9"}
	body := releaseFixture("v"+version, testAPK, win, apk)
	hit, err := parseAppRelease(body, current)
	if err != nil || hit.Stage != "available" || hit.Name != win || hit.assetID != 12 || len(hit.SHA256) != 64 {
		t.Fatalf("incorrect Windows asset: %+v %v", hit, err)
	}
	for _, old := range []string{"v0.9.1", "v0.9.9"} {
		hit, err := parseAppRelease(releaseFixture(old), current)
		if err != nil || hit.Stage != "latest" || hit.SHA256 != "" {
			t.Fatalf("downgrade accepted: %+v", hit)
		}
	}
	for _, bad := range [][]byte{
		releaseFixture("v0.10.0-beta", win),
		releaseFixture("v0.10.0", apk),
		releaseFixture("0.10.0", "../"+win),
		releaseFixture("v1.0.0", win),
		bytes.ReplaceAll(body, []byte("sha256:"), []byte("sha1:")),
		bytes.ReplaceAll(body, []byte("false"), []byte("true")),
		bytes.ReplaceAll(body, []byte("\"size\":18"), []byte("\"size\":999999999")),
	} {
		if _, err := parseAppRelease(bad, current); err == nil {
			t.Fatal("accepted invalid release", string(bad))
		}
	}
	current.Target = "android-arm64"
	hit, err = parseAppRelease(body, current)
	if err != nil || hit.Name != apk {
		t.Fatal("preferred a test APK over regular APK")
	}
	hit, err = parseAppRelease(releaseFixture(version, testAPK), current)
	if err != nil || hit.Name != testAPK {
		t.Fatal("test-only release not supported")
	}
}

func TestHarmonyReleaseTargets(t *testing.T) {
	const ver = "1.0.0"
	const arm = "FlowLens-1.0.0-harmonyos-arm64-unsigned.hap"
	const emu = "FlowLens-1.0.0-harmonyos-x64-emulator.hap"
	for target, want := range map[string]string{"harmonyos-arm64": arm, "harmonyos-x64": emu} {
		s, err := parseAppRelease(releaseFixture("v"+ver, arm, emu), appUpdateStatus{Target: target, Current: "0.9.0"})
		if err != nil || s.Name != want || s.Stage != "available" {
			t.Fatal("incorrect HAP", s, err)
		}
		abi := "arm64-v8a"
		if target == "harmonyos-x64" {
			abi = "x86_64"
		}
		var b bytes.Buffer
		z := zip.NewWriter(&b)
		for _, name := range []string{"module.json", "ets/modules.abc", "libs/" + abi + "/libapp.so", "libs/" + abi + "/libflutter.so", "libs/" + abi + "/libflowlens.so"} {
			f, err := z.Create(name)
			if err != nil {
				t.Fatal(err)
			}
			if _, err = io.WriteString(f, `{"app":{"bundleName":"dev.procs.flowlens","versionName":"1.0.0"}}`); err != nil {
				t.Fatal(err)
			}
		}
		if err = z.Close(); err != nil {
			t.Fatal(err)
		}
		h := sha256.Sum256(b.Bytes())
		s.SHA256 = hex.EncodeToString(h[:])
		s.Size = int64(b.Len())
		path := filepath.Join(t.TempDir(), s.Name)
		if err = os.WriteFile(path, b.Bytes(), 0600); err != nil {
			t.Fatal(err)
		}
		if signed, err := verifyUpdateFile(path, s); err != nil || signed {
			t.Fatal("unsigned HAP verification failed", err)
		}
		s.Version = "9.9.9"
		if _, err := verifyUpdateFile(path, s); err == nil {
			t.Fatal("ignored manifest version")
		}
		s.Version = ver
		if target == "harmonyos-arm64" {
			s.Target = "harmonyos-x64"
		} else {
			s.Target = "harmonyos-arm64"
		}
		if _, err := verifyUpdateFile(path, s); err == nil {
			t.Fatal("accepted other ABI")
		}
	}
}

func TestAppUpdateLocalOnlyAndExplicit(t *testing.T) {
	e := &Engine{home: t.TempDir()}
	for _, item := range []struct {
		remote       bool
		method, body string
		code         int
	}{
		{true, "GET", "", 403},
		{true, "POST", "{}", 403},
		{true, "POST", `{"action":"clear-apks","confirmed":true}`, 403},
		{true, "POST", `{"action":"export","confirmed":true}`, 403},
		{false, "GET", "", 200},
		{false, "POST", "{\"action\":\"check\",\"viaGH\":true}", 400},
		{false, "POST", "{\"action\":\"install\",\"confirmed\":true,\"path\":\"bad.exe\"}", 400},
		{false, "POST", "{\"action\":\"download\",\"confirmed\":true,\"url\":\"https://untrusted.invalid\"}", 400},
		{false, "POST", "{\"action\":\"page\"}", 400},
	} {
		r := httptest.NewRecorder()
		e.dispatch(r, httptest.NewRequest(item.method, "/flowlens/app-update", strings.NewReader(item.body)), item.remote)
		if r.Code != item.code {
			t.Fatalf("unexpected response %d: %s", r.Code, r.Body.String())
		}
	}
	st := appUpdateStatus{Target: "windows-x64", Stage: "ready", SHA256: strings.Repeat("af", 32), Name: "FlowLens-1.0.0-windows-x64-setup.exe"}
	e.appUpdates.status = st
	if _, err := e.runUpdate(context.Background(), "install", false, true, st.SHA256); err == nil {
		t.Fatal("allowed unsigned executable")
	}
	if _, err := e.runUpdate(context.Background(), "folder", false, true, "wrong"); err == nil {
		t.Fatal("accepted stale confirmation")
	}
	if _, err := e.runUpdate(context.Background(), "download", true, true, st.SHA256); err == nil {
		t.Fatal("switching to private API without a new check")
	}
}

func TestAndroidCleanupOnlyRemovesLocalDownloads(t *testing.T) {
	e := &Engine{home: t.TempDir()}
	dir, err := appUpdateDir(e.home)
	if err != nil {
		t.Fatal(err)
	}
	const current = "FlowLens-1.0.1-android-arm64-test.apk"
	const previous = "FlowLens-1.0.0-android-arm64.apk"
	keep := []string{"other.apk", "FlowLens-1.0.0-windows-x64.zip", ".flowlens-001.apk", "config.json"}
	for _, name := range append(keep, current, previous) {
		if err := os.WriteFile(filepath.Join(dir, name), []byte("123"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	sub := filepath.Join(dir, "FlowLens-1.0.2-android-arm64.apk")
	if err := os.Mkdir(sub, 0700); err != nil {
		t.Fatal(err)
	}
	linked := "FlowLens-1.0.3-android-arm64.apk"
	if os.Symlink(filepath.Join(dir, "config.json"), filepath.Join(dir, linked)) == nil {
		keep = append(keep, linked)
	}
	state := &e.appUpdates.status
	*state = appUpdateStatus{Current: "1.0.0", Target: "android-arm64", Stage: "ready", Name: current, Received: 3, SHA256: strings.Repeat("ab", 32)}
	get := httptest.NewRecorder()
	e.appUpdate(get, httptest.NewRequest("GET", "/flowlens/app-update", nil))
	if !strings.Contains(get.Body.String(), `"apkCount":2`) || !strings.Contains(get.Body.String(), `"apkBytes":6`) ||
		strings.Contains(get.Body.String(), previous) {
		t.Fatal(get.Body.String())
	}
	for _, bad := range []struct {
		target, stage, digest string
		confirmed, private    bool
	}{
		{"windows-x64", "ready", state.SHA256, true, false},
		{"android-arm64", "downloading", state.SHA256, true, false},
		{"android-arm64", "ready", state.SHA256, false, false},
		{"android-arm64", "ready", "other", true, false},
		{"android-arm64", "ready", state.SHA256, true, true},
	} {
		state.Target, state.Stage = bad.target, bad.stage
		if _, err := e.runUpdate(t.Context(), "clear-apks", bad.private, bad.confirmed, bad.digest); err == nil {
			t.Fatalf("unexpected cleanup: %+v", bad)
		}
	}
	if files, _, _ := cachedAPKs(e.home); len(files) != 2 {
		t.Fatal("cleanup before confirmation")
	}
	if _, err := e.runUpdate(t.Context(), "clear-apks", false, true, state.SHA256); err != nil {
		t.Fatal(err)
	}
	if files, _, err := cachedAPKs(e.home); err != nil || len(files) != 0 || state.Stage != "available" || state.Received != 0 {
		t.Fatal("failed cleanup", files, err, state)
	}
	for _, file := range append(keep, filepath.Base(sub)) {
		if _, err := os.Lstat(filepath.Join(dir, file)); err != nil {
			t.Fatalf("unrelated entry removed: %s", file)
		}
	}
	// After a manual app upgrade, there may be no active release offer.
	state.Stage, state.SHA256 = "latest", ""
	path := filepath.Join(dir, previous)
	if err := os.WriteFile(path, []byte("old"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := e.runUpdate(t.Context(), "clear-apks", false, true, ""); err != nil || state.Stage != "latest" {
		t.Fatal(err, state)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("previous download remains after restart")
	}
}

func TestAppUpdateRejectsBadDownloads(t *testing.T) {
	home := t.TempDir()
	payload := []byte("not an installer")
	hash := sha256.Sum256(payload)
	st := appUpdateStatus{Name: "FlowLens-0.9.0-windows-x64-setup.exe", Size: int64(len(payload)), SHA256: hex.EncodeToString(hash[:]), assetID: 23}
	for _, data := range [][]byte{nil, []byte("short"), bytes.Repeat([]byte("x"), len(payload)), append(bytes.Clone(payload), 0), payload} {
		read := func(_ context.Context, private bool, id int64, out io.Writer) error {
			if private || id != st.assetID {
				return errors.New("wrong asset id")
			}
			_, err := out.Write(data)
			return err
		}
		if _, err := storeUpdate(context.Background(), home, st, read, nil); err == nil {
			t.Fatal("bad package accepted")
		}
		files, err := os.ReadDir(filepath.Join(home, "updates"))
		if err != nil || len(files) != 0 {
			t.Fatal("left a partial installation file")
		}
	}
}
