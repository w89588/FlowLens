package engine

import (
	"bytes"
	"crypto/sha256"
	"crypto/x509"
	"errors"
	"fmt"
	"runtime"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

func userRootStore(readOnly bool) (windows.Handle, error) {
	name, err := windows.UTF16PtrFromString("ROOT")
	if err != nil {
		return 0, err
	}
	flags := uint32(windows.CERT_SYSTEM_STORE_CURRENT_USER | windows.CERT_STORE_OPEN_EXISTING_FLAG)
	if readOnly {
		flags |= windows.CERT_STORE_READONLY_FLAG
	}
	store, err := windows.CertOpenStore(windows.CERT_STORE_PROV_SYSTEM, 0, 0, flags, uintptr(unsafe.Pointer(name)))
	runtime.KeepAlive(name)
	return store, err
}

func matchingRoots(store windows.Handle, cert *x509.Certificate) (present bool, others int, err error) {
	// The user store may include machine or policy roots. Count each DER once.
	seen := make(map[[sha256.Size]byte]struct{})
	var entry *windows.CertContext
	for {
		// CertEnumCertificatesInStore releases the previous context, even at EOF.
		entry, err = windows.CertEnumCertificatesInStore(store, entry)
		if errors.Is(err, syscall.Errno(windows.CRYPT_E_NOT_FOUND)) || errors.Is(err, windows.ERROR_NO_MORE_FILES) {
			return present, len(seen), nil
		}
		if err != nil {
			return false, 0, err
		}
		raw := unsafe.Slice(entry.EncodedCert, entry.Length)
		if bytes.Equal(raw, cert.Raw) {
			present = true
			continue
		}
		other, parseErr := x509.ParseCertificate(raw)
		if parseErr == nil && other.IsCA && other.Subject.CommonName == cert.Subject.CommonName {
			seen[sha256.Sum256(raw)] = struct{}{}
		}
	}
}

func checkRootTrust(cert *x509.Certificate, report *caReport) {
	store, err := userRootStore(true)
	if err != nil {
		report.Detail = "无法打开当前用户的受信任根证书存储"
		return
	}
	defer windows.CertCloseStore(store, 0)
	present, count, err := matchingRoots(store, cert)
	if err != nil {
		report.Detail = "无法读取当前用户的受信任根证书列表"
		return
	}
	report.OldCount = count
	trusted := false
	report.Trusted = &trusted
	switch {
	case !report.Valid:
		report.Detail = "当前根证书无效或不在有效期内"
	case !present:
		report.Detail = "Windows 当前用户的受信任根证书中没有此指纹"
	default:
		if _, err := cert.Verify(x509.VerifyOptions{}); err != nil {
			report.Detail = "已找到当前证书，但 Windows 未通过证书链验证"
			return
		}
		trusted = true
		report.Detail = "Windows 当前用户已信任。使用独立证书库的应用仍需单独确认。"
	}
}

func addRoot(store windows.Handle, cert *x509.Certificate) error {
	ctx, err := windows.CertCreateCertificateContext(windows.X509_ASN_ENCODING, &cert.Raw[0], uint32(len(cert.Raw)))
	if err != nil {
		return err
	}
	defer windows.CertFreeCertificateContext(ctx)
	// Use the standard protected root store. Never replace another certificate.
	err = windows.CertAddCertificateContextToStore(store, ctx, windows.CERT_STORE_ADD_NEW, nil)
	if errors.Is(err, syscall.Errno(windows.CRYPT_E_EXISTS)) {
		return nil
	}
	return err
}

func (e *Engine) installCA(confirmedSHA256 string) error {
	cert := e.app.Engine.CA().GetCA()
	if err := confirmRoot(cert, confirmedSHA256); err != nil {
		return err
	}
	store, err := userRootStore(false)
	if err != nil {
		return fmt.Errorf("无法打开 Windows 当前用户的根证书存储：%w", err)
	}
	err = addRoot(store, cert)
	windows.CertCloseStore(store, 0)
	if errors.Is(err, windows.ERROR_CANCELLED) {
		return errors.New("已取消根证书安装")
	}
	if err != nil {
		return fmt.Errorf("Windows 未完成根证书安装：%w", err)
	}
	report := caReport{Valid: true}
	checkRootTrust(cert, &report)
	if report.Trusted == nil || !*report.Trusted {
		return errors.New(report.Detail)
	}
	return nil
}
