package engine

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func writeData(t *testing.T, dir, file, content string) {
	t.Helper()
	path := filepath.Join(dir, file)
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0600); err != nil {
		t.Fatal(err)
	}
}

func TestScoopDirectoryAndUpgrade(t *testing.T) {
	root := t.TempDir()
	base := filepath.Join(root, "Roaming")
	for _, version := range []string{"0.20.0", "current", "0.21.0"} {
		v := filepath.Join(root, "apps", "flowlens", version)
		writeData(t, v, "scoop-install.json", `{"bucket":"personal","architecture":"64bit"}`)
		exe := filepath.Join(v, "flowlens-core.exe")
		s, err := resolveStorage(base, exe, "")
		if err != nil || s.Current != filepath.Join(root, "persist", "flowlens", "userdata") {
			t.Fatal("Scoop", s, err)
		}
		if version == "0.20.0" {
			writeData(t, s.Current, "routing.json", "saved")
			writeData(t, base, "FlowLens/resident.json", "another installation")
		} else if b, err := os.ReadFile(filepath.Join(s.Current, "routing.json")); err != nil || string(b) != "saved" {
			t.Fatal("settings lost", err)
		}
		writeData(t, v, "scoop-install.json", `{"global":true}`)
		if scoopData(exe) != "" {
			t.Fatal("shared data for a global installation")
		}
	}
}

func TestWindowsStorageMigration(t *testing.T) {
	root := t.TempDir()
	base := filepath.Join(root, "Roaming")
	v := filepath.Join(root, "apps", "flowlens", "current")
	writeData(t, v, "install.json", "{}")
	exe := filepath.Join(v, "flowlens-core.exe")
	writeData(t, base, "Procs/routing.json", "old")
	writeData(t, base, "Procs/certificates/key", "test")
	open := func() *desktopStorage {
		s, err := resolveStorage(base, exe, "")
		if err != nil {
			t.Fatal(err)
		}
		return s
	}
	s := open()
	if s.Current != s.Default || s.Scoop == "" {
		t.Fatal("skipped existing settings", s)
	}
	if err := s.change("copy", s.Scoop); err != nil {
		t.Fatal(err)
	}
	if hasData(s.Scoop) {
		t.Fatal("live copy")
	}
	writeData(t, s.Current, "resident.json", "on exit")
	s = open()
	if s.Current != s.Scoop || s.Pending != "" {
		t.Fatal("did not switch", s)
	}
	for _, dir := range []string{s.Current, s.Default} {
		for file, value := range map[string]string{"routing.json": "old", "resident.json": "on exit", "certificates/key": "test"} {
			b, err := os.ReadFile(filepath.Join(dir, file))
			if err != nil || string(b) != value {
				t.Fatal("file changed", file, err)
			}
		}
	}
	if s.change("copy", s.Default) == nil {
		t.Fatal("would overwrite old settings")
	}
	if err := s.change("use", s.Default); err != nil {
		t.Fatal(err)
	}
	if err := s.change("cancel", ""); err != nil {
		t.Fatal(err)
	}
	if s = open(); s.Current != s.Scoop || s.Pending != "" {
		t.Fatal("cancel failed")
	}
	if err := s.change("use", s.Default); err != nil {
		t.Fatal(err)
	}
	if s = open(); s.Current != s.Default {
		t.Fatal("switch to existing")
	}
}

func TestCustomDirectoryAndFailure(t *testing.T) {
	root := t.TempDir()
	base := filepath.Join(root, "Roaming")
	exe := filepath.Join(root, "app", "flowlens-core.exe")
	custom := filepath.Join(root, "自选 数据")
	s, err := resolveStorage(base, exe, custom)
	if err != nil || s.Current != custom || !s.Environment || s.change("use", base) == nil {
		t.Fatal(s, err)
	}
	for _, path := range []string{"relative", `\\host\share\test`, `C:\`, filepath.Dir(exe), filepath.Join(root, "file:stream")} {
		if _, err := resolveStorage(base, exe, path); err == nil {
			t.Fatal("bad override", path)
		}
	}
	s, err = resolveStorage(base, exe, "")
	if err != nil {
		t.Fatal(err)
	}
	writeData(t, s.Current, "routing.json", "active")
	for _, path := range []string{base, filepath.Join(s.Current, "nested"), filepath.Dir(exe), s.Current} {
		if s.change("copy", path) == nil {
			t.Fatal("bad destination", path)
		}
	}
	if err := s.change("copy", custom); err != nil {
		t.Fatal(err)
	}
	writeData(t, custom, "unrelated", "keep")
	s, err = resolveStorage(base, exe, "")
	if err != nil || s.Current != s.Default || !strings.Contains(s.Warning, "失败") || hasData(custom) {
		t.Fatal("must not replace existing data", s, err)
	}
	if b, err := os.ReadFile(filepath.Join(custom, "unrelated")); err != nil || string(b) != "keep" {
		t.Fatal("other file changed")
	}
}
