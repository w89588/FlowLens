//go:build !android && !ohos

package engine

import (
	"context"
	"crypto/sha256"
	"crypto/x509"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/metacubex/mihomo/listener/sing_tun"
	"github.com/metacubex/mihomo/tunnel"
	"golang.org/x/sys/unix"
)

const mobileTunnel = false

type platformState struct {
	system bool
	tun    *sing_tun.Listener
}

func startupEnabled() bool  { return false }
func setStartup(bool) error { return errors.New("Linux 版暂不管理桌面自启动") }
func (e *Engine) setSystem(on bool) error {
	if on {
		return errors.New("请在应用内设置 HTTP 或 SOCKS5 代理")
	}
	return nil
}

func checkTunAccess() error {
	if err := unix.Access("/dev/net/tun", unix.R_OK|unix.W_OK); err != nil {
		return errors.New("无法访问 /dev/net/tun，请检查设备与权限")
	}
	var data [2]unix.CapUserData
	hdr := unix.CapUserHeader{Version: unix.LINUX_CAPABILITY_VERSION_3}
	if unix.Capget(&hdr, &data[0]) != nil || data[0].Effective&(1<<unix.CAP_NET_ADMIN) == 0 {
		return errors.New("Linux TUN 需要内核进程具有 CAP_NET_ADMIN 权限，手动代理仍可使用")
	}
	return nil
}
func (e *Engine) tunActive() bool { return e.platform.tun != nil }
func (e *Engine) setTun(on bool) error {
	if e.tunActive() == on {
		return nil
	}
	if !on {
		if err := e.platform.tun.Close(); err != nil {
			return err
		}
		e.platform.tun = nil
		return nil
	}
	if e.listener == nil {
		return errors.New("请先启动代理")
	}
	if err := checkTunAccess(); err != nil {
		return err
	}
	opts, err := e.linuxTunOptions()
	if err != nil {
		return err
	}
	l, err := sing_tun.New(opts, tunnel.Tunnel)
	if err != nil {
		return fmt.Errorf("Linux TUN 启动失败 %w", err)
	}
	e.platform.tun = l
	return nil
}
func (e *Engine) entryHealth(s *entryReport) {
	s.Proxy = "由各应用单独设置代理"
	if e.tunActive() {
		s.Adapter = "FlowLens · TUN 已启用"
	} else if err := checkTunAccess(); err != nil {
		s.Adapter = err.Error()
	}
}
func runningProcessNames() []string {
	entries, _ := os.ReadDir("/proc")
	names := []string{}
	for _, d := range entries {
		if _, err := strconv.Atoi(d.Name()); err != nil || !d.IsDir() {
			continue
		}
		path, err := os.Readlink(filepath.Join("/proc", d.Name(), "exe"))
		if err == nil && filepath.IsAbs(path) {
			names = append(names, filepath.Base(path))
		}
	}
	slices.Sort(names)
	return slices.Compact(names)
}

func checkRootTrust(cert *x509.Certificate, r *caReport) {
	r.Manual = true
	// Reload the local PEM bundle on every check. SystemCertPool may be cached.
	r.Detail = "可导出公开证书供测试应用使用。不同应用的信任库可能不同。"
	for _, path := range []string{"/etc/ssl/certs/ca-certificates.crt", "/etc/pki/tls/certs/ca-bundle.crt", "/etc/ssl/ca-bundle.pem", "/etc/ssl/cert.pem"} {
		data, err := os.ReadFile(path)
		roots := x509.NewCertPool()
		if err != nil || !roots.AppendCertsFromPEM(data) {
			continue
		}
		_, err = cert.Verify(x509.VerifyOptions{Roots: roots, KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageAny}})
		trusted := err == nil
		r.Trusted = &trusted
		r.Detail = "已检查 " + path + "。" + r.Detail
		return
	}
}
func (e *Engine) installCA(string) error {
	return errors.New("请导出公开证书并在测试应用中手动配置信任")
}

func linuxLink() linkObservation {
	// Sample the default interface without dialing or publishing addresses.
	routes, err := os.ReadFile("/proc/net/route")
	if err != nil {
		return linkObservation{}
	}
	best := int64(1 << 62)
	var v linkObservation
	for _, row := range strings.Split(string(routes), "\n") {
		p := strings.Fields(row)
		if len(p) < 8 || p[1] != "00000000" || p[7] != "00000000" || p[0] == "FlowLens" {
			continue
		}
		metric, err := strconv.ParseInt(p[6], 10, 64)
		if err != nil || metric >= best {
			continue
		}
		dev, err := net.InterfaceByName(p[0])
		if err != nil || dev.Flags&net.FlagUp == 0 {
			continue
		}
		addrs, err := dev.Addrs()
		if err != nil {
			continue
		}
		best = metric
		v = linkObservation{known: true, online: true, kind: dev.Name, identity: sha256.Sum256([]byte(fmt.Sprint(dev.Name, "/", p[2], "/", addrs)))}
	}
	return v
}
func (e *Engine) watchLink(ctx context.Context) {
	go func() {
		tick := time.NewTicker(10 * time.Second)
		defer tick.Stop()
		for {
			next := linuxLink()
			e.mu.Lock()
			e.observeLink(time.Now(), next, false)
			e.mu.Unlock()
			select {
			case <-ctx.Done():
				return
			case <-tick.C:
			}
		}
	}()
}
func (e *Engine) sceneLinkCurrent() bool { return false }
func (e *Engine) sceneProxySafe() bool   { return false }
