//go:build !windows

package engine

import (
	"archive/zip"
	"context"
	"errors"
	"io"
	"os"
)

func readPrivateRelease(context.Context, string, string, io.Writer) error {
	return errors.New("请从浏览器登录 GitHub 后获取私有发布")
}

// Android's package manager verifies the package ID and signer before the
// system installation prompt. Reject packages without an ARM64 Flutter app.
func verifyPlatformPackage(_ string, f *os.File, size int64) (bool, error) {
	archive, err := zip.NewReader(f, size)
	if err == nil {
		manifest, app, flutter := false, false, false
		for _, item := range archive.File {
			if item.UncompressedSize64 == 0 {
				continue
			}
			switch item.Name {
			case "AndroidManifest.xml":
				manifest = true
			case "lib/arm64-v8a/libapp.so":
				app = true
			case "lib/arm64-v8a/libflutter.so":
				flutter = true
			}
		}
		if manifest && app && flutter {
			return false, nil
		}
	}
	return false, errors.New("下载文件不是有效的 Android ARM64 安装包")
}

func markUpdateSource(string) error { return nil }
func openAppUpdate(string) error    { return errors.New("请从 Android 应用打开更新项目") }
