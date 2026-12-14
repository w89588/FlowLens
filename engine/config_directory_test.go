package engine

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"os"
	"path/filepath"
	"testing"

	"golang.org/x/crypto/scrypt"
)

func TestConfigDirectoryMigration(t *testing.T) {
	base := t.TempDir()
	old := filepath.Join(base, "Procs")
	current := filepath.Join(base, "FlowLens")
	if err := os.Mkdir(old, 0700); err != nil {
		t.Fatal(err)
	}
	if dir, err := ConfigDirectory(base); err != nil || dir != current {
		t.Fatal("claimed an unrelated folder", dir, err)
	}
	write := func(dir, value string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, "routing.json"), []byte(value), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write(old, "previous")
	if dir, err := ConfigDirectory(base); err != nil || dir != old {
		t.Fatal("wrong directory for lock", dir, err)
	}
	if err := migrateConfiguration(base); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(old, 0700); err != nil {
		t.Fatal("previous directory not migrated", err)
	}
	write(old, "separate")
	if err := migrateConfiguration(base); err != nil {
		t.Fatal(err)
	}
	for dir, text := range map[string]string{old: "separate", current: "previous"} {
		if b, err := os.ReadFile(filepath.Join(dir, "routing.json")); err != nil || string(b) != text {
			t.Fatal("existing data replaced", err)
		}
	}
}

func TestBackupHeaderMigration(t *testing.T) {
	const password = "sample-password"
	salt := make([]byte, 16)
	key, err := scrypt.Key([]byte(password), salt, 1<<15, 8, 1, 32)
	if err != nil {
		t.Fatal(err)
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		t.Fatal(err)
	}
	a, err := cipher.NewGCMWithRandomNonce(block)
	if err != nil {
		t.Fatal(err)
	}
	header := []byte("PROCS-BACKUP\x01")
	contents := []byte("previous configuration")
	old := a.Seal(append(header, salt...), nil, contents, header)
	out, err := portableCrypt(old, password, false)
	if err != nil || !bytes.Equal(out, contents) {
		t.Fatal("legacy backup", err)
	}
	forged := append([]byte(backupHeader), old[len(header):]...)
	if _, err = portableCrypt(forged, password, false); err == nil {
		t.Fatal("accepted unauthenticated header")
	}
	fresh, err := portableCrypt(out, password, true)
	if err != nil || !bytes.HasPrefix(fresh, []byte("FLOWLENS-BACKUP\x01")) {
		t.Fatal("new backup format", err)
	}
}
