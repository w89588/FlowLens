//go:build linux && ohos && !android

package engine

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestHarmonyKeyMigration(t *testing.T) {
	old := settingsKeyWrapper
	t.Cleanup(func() { settingsKeyWrapper = old })
	dir := t.TempDir()
	plain, err := settingsKey(dir, true)
	if err != nil {
		t.Fatal(err)
	}
	key := bytes.Repeat([]byte{1}, 32)
	if err = ConfigureHarmonyKeys(key); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		restored, err := settingsKey(dir, false)
		if err != nil || !bytes.Equal(restored, plain) {
			t.Fatal("failed to migrate the sandbox key", err)
		}
	}
	data, err := os.ReadFile(filepath.Join(dir, "settings.key"))
	if err != nil || len(data) != 60 || bytes.Contains(data, plain) {
		t.Fatal("plain key retained", err)
	}
	if err = ConfigureHarmonyKeys(bytes.Repeat([]byte{2}, 32)); err != nil {
		t.Fatal(err)
	}
	if _, err = settingsKey(dir, true); err == nil {
		t.Fatal("foreign HUKS key accepted")
	}
	if err = ConfigureHarmonyKeys(key); err != nil {
		t.Fatal(err)
	}
	again, err := settingsKey(dir, false)
	if err != nil || !bytes.Equal(again, plain) {
		t.Fatal("failed to preserve original key", err)
	}
}
