package engine

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"net"
	"net/http"
	"net/netip"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

func parseLocalIPs(value string) ([]netip.Addr, error) {
	if value == "denied" {
		return nil, errors.New("请在系统设置中允许流镜访问局域网后重试")
	}
	var out []netip.Addr
	for _, item := range strings.Fields(value) {
		addr, err := netip.ParseAddr(item)
		if err != nil || addr.Zone() != "" || addr.Is4In6() {
			return nil, errors.New("无法读取本机网络地址，请重新连接 Wi-Fi 后重试")
		}
		out = append(out, addr)
	}
	return out, nil
}

// Only offer the current device's private IPv4 addresses. Never substitute
// another interface (or a wildcard) when the network changes after selection.
func pairAddresses() ([]string, error) {
	ips, err := localIPs(true)
	if err != nil {
		return nil, err
	}
	return privateLANAddresses(ips), nil
}

func privateLANAddresses(ips []netip.Addr) []string {
	out := make([]string, 0, len(ips))
	for _, ip := range ips {
		if ip.Is4() && ip.IsPrivate() && !slices.Contains(out, ip.String()) {
			out = append(out, ip.String())
		}
	}
	return out
}

type pairing struct {
	mu      sync.Mutex
	srv     *http.Server
	active  atomic.Bool
	pending atomic.Pointer[map[string]string]
}

func (e *Engine) closePairing() {
	e.pairing.mu.Lock()
	defer e.pairing.mu.Unlock()
	e.stopPairLocked()
}
func (e *Engine) stopPairLocked() {
	if e.pairing.srv != nil {
		_ = e.pairing.srv.Close()
		e.pairing.srv = nil
	}
	e.pairing.pending.Store(nil)
	e.pairing.active.Store(false)
	e.pairPort.Store(0)
}
func (e *Engine) pair(on, lan bool, host string, invite bool) (any, error) {
	e.pairing.mu.Lock()
	defer e.pairing.mu.Unlock()
	e.stopPairLocked()
	if !on {
		return nil, nil
	}
	addr := "127.0.0.1"
	if lan {
		list, err := pairAddresses()
		if err != nil {
			return nil, err
		}
		if host == "" || !slices.Contains(list, host) {
			return nil, errors.New("本机局域网地址已变化，请确认两台设备连接同一局域网后重新配对")
		}
		addr = host
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, err
	}
	expiry := time.Now().Add(30 * time.Minute)
	if invite {
		expiry = time.Now().Add(2 * time.Minute)
	}
	tmpl := &x509.Certificate{SerialNumber: big.NewInt(time.Now().UnixNano()), NotBefore: time.Now().Add(-time.Minute), NotAfter: expiry, IPAddresses: []net.IP{net.ParseIP(addr)}, KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		return nil, err
	}
	ln, err := net.Listen("tcp4", net.JoinHostPort(addr, "0"))
	if err != nil && lan {
		return nil, errors.New("无法监听所选局域网地址，请检查局域网权限和网络连接后重试")
	}
	if err != nil {
		return nil, err
	}
	tlsLn := tls.NewListener(ln, &tls.Config{MinVersion: tls.VersionTLS13, Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}}})
	sum := sha256.Sum256(der)
	secret := token()
	info := map[string]string{"api": "flowlens", "base": "https://" + ln.Addr().String(), "token": secret, "sha256": hex.EncodeToString(sum[:])}
	var claimed atomic.Bool
	var attempts atomic.Int32
	pin := ""
	if !lan {
		n, err := rand.Int(rand.Reader, big.NewInt(100000000))
		if err != nil {
			ln.Close()
			return nil, err
		}
		pin = fmt.Sprintf("%08d", n.Int64())
		info["code"] = strconv.Itoa(ln.Addr().(*net.TCPAddr).Port) + "-" + pin
	}
	server := &http.Server{ReadHeaderTimeout: 5 * time.Second, IdleTimeout: 20 * time.Second, Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Origin") != "" || time.Now().After(expiry) {
			http.Error(w, "expired", 403)
			return
		}
		if !lan && r.URL.Path == "/usb" && r.Method == "POST" {
			provided := r.Header.Get("X-FlowLens-Pin")
			if provided == "" {
				provided = r.Header.Get("X-Procs-Pin") // Desktop before 0.19.
			}
			if attempts.Add(1) > 5 || !eq(provided, pin) || claimed.Swap(true) {
				http.Error(w, "denied", 403)
				return
			}
			send(w, info, nil)
			return
		}
		if !eq(r.Header.Get("Authorization"), "Bearer "+secret) || r.URL.Path == "/api/ws" {
			http.Error(w, "denied", 403)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		if invite {
			if r.URL.Path != "/claim" || r.Method != "POST" {
				http.Error(w, "claim only", 403)
				return
			}
			data := map[string]string{}
			if json.NewDecoder(http.MaxBytesReader(w, r.Body, 2048)).Decode(&data) != nil || len(data["token"]) != 64 || len(data["sha256"]) != 64 {
				http.Error(w, "invalid", 400)
				return
			}
			peer, _, _ := net.SplitHostPort(r.RemoteAddr)
			_, port, err := net.SplitHostPort(strings.TrimPrefix(data["base"], "https://"))
			if err != nil {
				http.Error(w, "invalid", 400)
				return
			}
			if claimed.Swap(true) {
				http.Error(w, "expired", 403)
				return
			}
			data["base"] = "https://" + net.JoinHostPort(peer, port)
			e.pairing.pending.Store(&data)
			send(w, true, nil)
			return
		}
		e.dispatch(w, r, true)
	})}
	e.pairing.srv = server
	e.pairing.active.Store(true)
	e.pairPort.Store(int32(ln.Addr().(*net.TCPAddr).Port))
	go server.Serve(tlsLn)
	time.AfterFunc(time.Until(expiry), func() {
		e.pairing.mu.Lock()
		defer e.pairing.mu.Unlock()
		if e.pairing.srv == server {

			e.stopPairLocked()
		}
	})
	return info, nil
}
