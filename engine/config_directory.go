package engine

import (
	"errors"
	"os"
	"path/filepath"
)

// ConfigDirectory also identifies the directory Linux must lock before New.
// Renaming a directory on the same filesystem preserves that lock, the key
// and all the data it protects as a unit. Don't merge two installations.
func ConfigDirectory(base string) (string, error) {
	current := filepath.Join(base, "FlowLens")
	old := filepath.Join(base, "Procs")
	for _, dir := range []string{current, old} {
		st, err := os.Lstat(dir)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil || !st.IsDir() || st.Mode()&os.ModeSymlink != 0 {
			return "", errors.New("无法确认配置目录，请检查目录权限和符号链接")
		}
		if dir == current {
			return current, nil
		}
		// Only claim a directory with recognizable files from an older build.
		for _, marker := range []string{"routing.json", "resident.json", "GeoIP.dat", "geoip.metadb", "settings.key", "port.json", "certificates/sniffy-ca.crt"} {
			file, err := os.Lstat(filepath.Join(old, marker))
			if err == nil && file.Mode().IsRegular() {
				return old, nil
			}
			if err != nil && !errors.Is(err, os.ErrNotExist) {
				return "", err
			}
		}
	}
	return current, nil
}

func migrateConfiguration(base string) error {
	dir, err := ConfigDirectory(base)
	if err != nil {
		return err
	}
	current := filepath.Join(base, "FlowLens")
	if dir != current {
		if err := os.Rename(dir, current); err != nil {
			return errors.New("无法迁移旧版配置，请退出旧版并检查目录权限。原配置已保留。")
		}
	}
	return nil
}
