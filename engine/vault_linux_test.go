//go:build !android

package engine

import (
	"bytes"
	"net/netip"
	"os"
	"path/filepath"
	"testing"

	"github.com/mintfog/sniffy/internal/platform"
)

func TestLinuxVaultPersistenceAndIntegrity(t *testing.T) {
	old := platform.FlowLensHome
	platform.FlowLensHome = t.TempDir()
	t.Cleanup(func() { platform.FlowLensHome = old })
	plain := []byte("example configuration")
	first, err := localCrypt(plain, true)
	if err != nil {
		t.Fatal(err)
	}
	next, err := localCrypt(plain, true)
	if err != nil || bytes.Equal(first, next) || bytes.Contains(first, plain) {
		t.Fatalf("expected fresh authenticated encryption: %v", err)
	}
	decoded, err := localCrypt(first, false)
	if err != nil || !bytes.Equal(plain, decoded) {
		t.Fatalf("reopen: %v", err)
	}
	first[len(first)-1] ^= 1
	if _, err := localCrypt(first, false); err == nil {
		t.Fatal("accepted tampered data")
	}
	dir, err := platform.ConfigDir()
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "settings.key")
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if _, err := localCrypt(next, false); err == nil {
		t.Fatal("decrypted without a key")
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("read created a new key")
	}
}

func TestLinuxKeyRejectsSharedAndRedirectedFiles(t *testing.T) {
	dir := t.TempDir()
	if _, err := settingsKey(dir, true); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "settings.key")
	if err := os.Chmod(path, 0644); err != nil {
		t.Fatal(err)
	}
	if _, err := settingsKey(dir, true); err == nil {
		t.Fatal("accepted shared key")
	}
	if err := os.Chmod(path, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(path, path+".old"); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(path+".old", path); err != nil {
		t.Fatal(err)
	}
	if _, err := settingsKey(dir, true); err == nil {
		t.Fatal("followed a symlink")
	}
}

func TestLinuxTunExclusionsAndUnavailableActions(t *testing.T) {
	e := &Engine{tunPrefs: defaultTunPrefs()}
	e.tunPrefs.Exclude = []string{"192.168.0.0/16", "fd00:abcd::/48"}
	prefixes := e.tunOptions().RouteExcludeAddress
	if len(prefixes) != 2 || prefixes[0] != netip.MustParsePrefix(e.tunPrefs.Exclude[0]) || prefixes[1] != netip.MustParsePrefix(e.tunPrefs.Exclude[1]) {
		t.Fatalf("lost route exclusions: %v", prefixes)
	}
	if e.setSystem(true) == nil || e.setTun(true) == nil || setStartup(true) == nil || e.tunActive() {
		t.Fatal("claimed system integration without a listener")
	}
	if e.sceneView()["supported"] != mobileTunnel {
		t.Fatal("unexpected network scene support")
	}
}
