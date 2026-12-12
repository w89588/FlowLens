package engine

import (
	"crypto/x509"
	"errors"
)

// The AndroidCAStore provider is only available to the native Android host.
func checkRootTrust(_ *x509.Certificate, report *caReport) {
	report.Android = true
	report.Detail = "请在本机检查 Android 证书存储"
}

func (e *Engine) installCA(string) error {
	return errors.New("请在 Android 设备上通过系统界面安装 CA 证书")
}
