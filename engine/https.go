package engine

import (
	"context"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"time"

	"golang.org/x/net/idna"
)

// HTTPSSettings is separate from the process/hostname capture filter. It is
// read and written under Engine.mu and never sent to paired devices.
type HTTPSSettings struct {
	Enabled bool     `json:"enabled"`
	Mode    string   `json:"mode"`
	Allow   []string `json:"allow"`
	Deny    []string `json:"deny"`
}

const httpsFile = "https.json"

func defaultHTTPS() HTTPSSettings {
	return HTTPSSettings{Mode: "allow", Allow: []string{}, Deny: []string{}}
}

func normalizeHosts(hosts []string) ([]string, error) {
	if len(hosts) > 1024 {
		return nil, errors.New("每组最多 1024 个域名")
	}
	list := make([]string, 0, len(hosts))
	seen := make(map[string]bool, len(hosts))
	for i, raw := range hosts {
		name, wild := strings.CutPrefix(strings.TrimSpace(raw), "*.")
		name = strings.TrimSuffix(name, ".")
		invalid := func() error {
			return fmt.Errorf("第 %d 项无效，请填写域名、IP 或 *.example.com，不含协议、端口和路径", i+1)
		}
		if name == "" || len(name) > 1024 {
			return nil, invalid()
		}
		if ip, err := netip.ParseAddr(name); err == nil {
			if wild || ip.Zone() != "" {
				return nil, invalid()
			}
			name = ip.String()
		} else {
			ascii, err := idna.Lookup.ToASCII(name)
			if err != nil || len(ascii) > 253 || ascii == "" {
				return nil, invalid()
			}
			name = strings.ToLower(ascii)
			for _, label := range strings.Split(name, ".") {
				if len(label) == 0 || len(label) > 63 || strings.ContainsAny(label, "*/\\:@#?") {
					return nil, invalid()
				}
			}
			if wild {
				name = "*." + name
			}
		}
		if !seen[name] {
			seen[name] = true
			list = append(list, name)
		}
	}
	return list, nil
}

func (s HTTPSSettings) normalized() (HTTPSSettings, error) {
	if s.Mode != "all" && s.Mode != "allow" && s.Mode != "deny" {
		return s, errors.New("请选择全部域名、仅白名单或黑名单除外")
	}
	var err error
	if s.Allow, err = normalizeHosts(s.Allow); err != nil {
		return s, fmt.Errorf("白名单%w", err)
	}
	if s.Deny, err = normalizeHosts(s.Deny); err != nil {
		return s, fmt.Errorf("黑名单%w", err)
	}
	if s.Enabled && s.Mode == "allow" && len(s.Allow) == 0 {
		return s, errors.New("请先添加授权解密的域名")
	}
	if s.Enabled && s.Mode == "deny" && len(s.Deny) == 0 {
		return s, errors.New("请添加排除的域名，或明确选择全部域名")
	}
	return s, nil
}

func readHTTPS(home string) (HTTPSSettings, error) {
	b, err := os.ReadFile(filepath.Join(home, httpsFile))
	if errors.Is(err, os.ErrNotExist) {
		return defaultHTTPS(), nil
	}
	if err != nil {
		return defaultHTTPS(), err
	}
	var s HTTPSSettings
	if err = json.Unmarshal(b, &s); err != nil {
		return defaultHTTPS(), err
	}
	// A previous authorization must never turn decryption on at startup.
	s.Enabled = false
	s, err = s.normalized()
	if err != nil {
		return defaultHTTPS(), err
	}
	return s, nil
}

func (s HTTPSSettings) save(home string) error {
	s.Enabled = false
	data, err := json.Marshal(s)
	if err != nil {
		return err
	}
	temp, err := os.CreateTemp(home, ".https-*.tmp")
	if err != nil {
		return err
	}
	defer os.Remove(temp.Name())
	_, writeErr := temp.Write(data)
	err = temp.Close()
	if writeErr != nil {
		return writeErr
	}
	if err != nil {
		return err
	}
	return os.Rename(temp.Name(), filepath.Join(home, httpsFile))
}

func (e *Engine) updateHTTPS(w http.ResponseWriter, r *http.Request) {
	var s HTTPSSettings
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20))
	dec.DisallowUnknownFields()
	if dec.Decode(&s) != nil || dec.Decode(&struct{}{}) != io.EOF {
		send(w, nil, errors.New("HTTPS 设置格式错误"))
		return
	}
	s, err := e.saveHTTPS(r.Context(), s)
	send(w, s, err)
}

func (e *Engine) saveHTTPS(ctx context.Context, s HTTPSSettings) (HTTPSSettings, error) {
	s, err := s.normalized()
	if err != nil {
		return s, err
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	if err = ctx.Err(); err != nil {
		return s, err
	}
	// Turning off must still take effect if the disk is full or read-only.
	if err = s.save(e.home); err != nil {
		if !s.Enabled && e.https.Enabled {
			off := e.https
			off.Enabled = false
			if stopErr := e.applyCapture(*e.capture.Load(), off); stopErr != nil {
				return s, stopErr
			}
			err = fmt.Errorf("已关闭解密，名单未能保存。%w", err)
		}
		return s, err
	}
	if err = e.applyCapture(*e.capture.Load(), s); err != nil {
		return s, err
	}
	if e.warning == httpsReadWarning {
		e.warning = ""
	}
	return s, nil
}

const httpsReadWarning = "HTTPS 设置读取失败，已关闭解密。请重新保存设置。"

// The public list exposes fingerprints and host metadata only. The upstream
// service validates that the key matches and keeps server keys in memory.
func (e *Engine) importServerCert(w http.ResponseWriter, r *http.Request) {
	var entry struct {
		CertPEM string `json:"certPEM"`
		KeyPEM  string `json:"keyPEM"`
	}
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 5<<20))
	dec.DisallowUnknownFields()
	if dec.Decode(&entry) != nil || dec.Decode(&struct{}{}) != io.EOF ||
		len(entry.CertPEM) > 2<<20 || len(entry.KeyPEM) > 2<<20 {
		send(w, nil, errors.New("请分别选择不超过 2 MiB 的 PEM 证书和私钥"))
		return
	}
	block, _ := pem.Decode([]byte(entry.CertPEM))
	if block == nil || block.Type != "CERTIFICATE" {
		send(w, nil, errors.New("无法读取 PEM 站点证书"))
		return
	}
	leaf, err := x509.ParseCertificate(block.Bytes)
	if err != nil || leaf.IsCA {
		send(w, nil, errors.New("仅支持站点证书，请勿导入 CA 的私钥"))
		return
	}
	now := time.Now()
	if now.Before(leaf.NotBefore) || now.After(leaf.NotAfter) {
		send(w, nil, errors.New("站点证书尚未生效或已经过期"))
		return
	}
	item, err := e.app.Service.ImportServerCert(entry.CertPEM, entry.KeyPEM)
	send(w, item, err)
}
