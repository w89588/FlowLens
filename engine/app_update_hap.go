package engine

import (
	"archive/zip"
	"encoding/json"
	"errors"
	"io"
	"os"
)

// A matching GitHub digest does not make an unsigned HAP installable. Validate
// identity, version and ABI as well, and only offer export for external signing.
func verifyHap(file *os.File, s appUpdateStatus) error {
	invalid := errors.New("鸿蒙开发包的应用标识、版本或架构不匹配")
	abi := map[string]string{"harmonyos-arm64": "arm64-v8a", "harmonyos-x64": "x86_64"}[s.Target]
	archive, err := zip.NewReader(file, s.Size)
	if err != nil || abi == "" {
		return invalid
	}
	required := map[string]bool{"module.json": true, "libs/" + abi + "/libflutter.so": true, "libs/" + abi + "/libapp.so": true, "libs/" + abi + "/libflowlens.so": true, "ets/modules.abc": true}
	for _, item := range archive.File {
		pending, requiredFile := required[item.Name]
		if !requiredFile {
			continue
		}
		if !pending || item.UncompressedSize64 == 0 {
			return invalid
		}
		required[item.Name] = false
		if item.Name != "module.json" {
			continue
		}
		if item.UncompressedSize64 > 1<<20 {
			return invalid
		}
		r, err := item.Open()
		if err != nil {
			return invalid
		}
		body, err := io.ReadAll(io.LimitReader(r, 1<<20+1))
		r.Close()
		var manifest struct {
			App struct{ BundleName, VersionName string }
		}
		if err != nil || json.Unmarshal(body, &manifest) != nil || manifest.App.BundleName != "dev.procs.flowlens" || manifest.App.VersionName != s.Version {
			return invalid
		}
	}
	for _, missing := range required {
		if missing {
			return invalid
		}
	}
	return nil
}
