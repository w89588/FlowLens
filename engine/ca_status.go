package engine

import (
	"bytes"
	"crypto/sha256"
	"crypto/x509"
	"errors"
	"fmt"
	"time"
)

// DER contains the public root only. The Android UI passes it to the native
// certificate store check, which runs under the device user's Android profile.
type caReport struct {
	Manual    bool      `json:"manual,omitempty"`
	Android   bool      `json:"android,omitempty"`
	Name      string    `json:"name"`
	SHA256    string    `json:"sha256"`
	NotBefore time.Time `json:"notBefore"`
	NotAfter  time.Time `json:"notAfter"`
	Valid     bool      `json:"valid"`
	Trusted   *bool     `json:"trusted"`
	OldCount  int       `json:"oldCount"`
	Detail    string    `json:"detail"`
	DER       []byte    `json:"der"`
}

func describeCA(cert *x509.Certificate, now time.Time) caReport {
	return caReport{
		Name: cert.Subject.CommonName, SHA256: fmt.Sprintf("%X", sha256.Sum256(cert.Raw)),
		NotBefore: cert.NotBefore.UTC(), NotAfter: cert.NotAfter.UTC(), DER: cert.Raw,
		Valid: cert.IsCA && cert.KeyUsage&x509.KeyUsageCertSign != 0 &&
			!now.Before(cert.NotBefore) && !now.After(cert.NotAfter) &&
			bytes.Equal(cert.RawIssuer, cert.RawSubject) && cert.CheckSignatureFrom(cert) == nil,
	}
}

func (e *Engine) caStatus() (any, error) {
	cert := e.app.Engine.CA().GetCA()
	report := describeCA(cert, time.Now())
	checkRootTrust(cert, &report)
	return report, nil
}

// Never accept caller-supplied CA material. Bind the user's confirmation to
// the same certificate whose fingerprint the UI displayed.
func confirmRoot(cert *x509.Certificate, confirmedSHA256 string) error {
	report := describeCA(cert, time.Now())
	if confirmedSHA256 != report.SHA256 {
		return errors.New("请刷新并确认当前根证书的 SHA-256 指纹")
	}
	if !report.Valid {
		return errors.New("当前根证书无效或不在有效期内，无法安装")
	}
	return nil
}
