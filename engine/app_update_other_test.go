//go:build !windows

package engine

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"
)

func TestAndroidUpdateRestoresAndRechecksPrivateAPK(t *testing.T) {
	e := &Engine{home: t.TempDir()}
	const name = "FlowLens-9.1.2-android-arm64-test.apk"
	var buf bytes.Buffer
	z := zip.NewWriter(&buf)
	for _, entry := range []string{"AndroidManifest.xml", "lib/arm64-v8a/libapp.so", "lib/arm64-v8a/libflutter.so"} {
		f, err := z.Create(entry)
		if err != nil {
			t.Fatal(err)
		}
		if _, err = f.Write([]byte(entry)); err != nil {
			t.Fatal(err)
		}
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	hash := sha256.Sum256(buf.Bytes())
	digest := hex.EncodeToString(hash[:])
	fixture := strings.NewReplacer(strings.Repeat("ab", 32), digest, `"size":18`, `"size":`+strconv.Itoa(buf.Len())).Replace(string(releaseFixture("v9.1.2", name)))
	dir, err := appUpdateDir(e.home)
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, name)
	if err = os.WriteFile(path, buf.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	state := &e.appUpdates
	state.status = appUpdateStatus{Target: "android-arm64", Current: Version}
	check := func() appUpdateStatus {
		state.mu.Lock()
		defer state.mu.Unlock()
		return e.checkReleaseLocked(t.Context(), false, false, time.Now(), func(_ context.Context, _ bool, _ int64, w io.Writer) error {
			_, err := io.WriteString(w, fixture)
			return err
		})
	}
	if s := check(); s.Stage != "ready" || s.Received != int64(buf.Len()) {
		t.Fatal(s)
	}
	for _, action := range []string{"export", "install"} {
		if _, err := e.runUpdate(t.Context(), action, false, true, "stale"); err == nil {
			t.Fatal("stale digest accepted")
		}
		result, err := e.runUpdate(t.Context(), action, false, true, digest)
		if data, ok := result.(map[string]string); err != nil || !ok || len(data) != 1 || data["apkName"] != name {
			t.Fatal(result, err)
		}
	}
	buf.Bytes()[0] ^= 1
	if err = os.WriteFile(path, buf.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	result, err := e.runUpdate(t.Context(), "export", false, true, digest)
	if s, ok := result.(appUpdateStatus); err != nil || !ok || s.Stage != "available" || s.Message == "" {
		t.Fatal("changed APK exported", result, err)
	}
	state.status.Stage = "ready"
	if s := check(); s.Stage != "available" {
		t.Fatal("cached APK reused after tampering", s)
	}
}
