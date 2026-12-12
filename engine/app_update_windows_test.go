package engine

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"io"
	"os"
	"path/filepath"
	"testing"
)

func TestAppUpdateUnsignedWindowsFixture(t *testing.T) {
	// The local Go test binary is an existing unsigned PE. Never start a child
	// process and never contact GitHub or an installation service in this test.
	current, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	f, err := os.Open(current)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	hash := sha256.New()
	size, err := io.Copy(hash, f)
	if err != nil {
		t.Fatal(err)
	}
	s := appUpdateStatus{Name: "FlowLens-0.9.0-windows-x64-setup.exe", Target: "windows-x64", Stage: "ready", Size: size, SHA256: hex.EncodeToString(hash.Sum(nil))}
	read := func(_ context.Context, _ bool, _ int64, w io.Writer) error {
		_, err := io.Copy(w, io.NewSectionReader(f, 0, size))
		return err
	}
	home := t.TempDir()
	var received int64
	signed, err := storeUpdate(context.Background(), home, s, read, func(n int64) { received = n })
	if err != nil || signed || received != size {
		t.Fatalf("expected verified but unsigned package: signed=%t received=%d err=%v", signed, received, err)
	}
	path := filepath.Join(home, "updates", s.Name)
	if _, err = os.Stat(path + ":Zone.Identifier"); err != nil {
		t.Fatal("download lacks source-zone tag", err)
	}
	if err = os.WriteFile(path, []byte("modified"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err = verifyUpdateFile(path, s); err == nil {
		t.Fatal("accepted changed file")
	}
}
