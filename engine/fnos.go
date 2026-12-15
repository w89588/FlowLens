//go:build linux && fnos

package engine

import (
	"crypto/sha256"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"path"
	"strconv"
	"strings"
	"sync"
	"time"
)

const fnRoot = "/app/flowlens"

// FnOS is mounted only on the private gateway socket. The desktop API's
// bearer credential must never be returned to the browser.
func (e *Engine) FnOS(webDir string) http.Handler {
	assets := http.FileServer(http.FS(os.DirFS(webDir)))
	var phones sync.Map
	go func() {
		<-e.lifecycle.Done()
		phones.Range(func(_, value any) bool { value.(*fnPhone).close(); return true })
	}()
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Content-Security-Policy", "default-src 'self'; frame-ancestors 'self'; style-src 'self' 'unsafe-inline'; script-src 'self' 'wasm-unsafe-eval' blob:; worker-src 'self' blob:; img-src 'self' data: blob:; font-src 'self' data:; base-uri 'self'; object-src 'none'")
		uid := r.Header.Get("X-Trim-Userid")
		if _, err := strconv.ParseUint(uid, 10, 32); err != nil || r.Header.Get("X-Trim-Isadmin") != "true" {
			http.Error(w, "仅限飞牛管理员", 403)
			return
		}
		p, ok := strings.CutPrefix(r.URL.Path, fnRoot)
		if !ok || p != "" && !strings.HasPrefix(p, "/") || p != "" && path.Clean(p) != p {
			http.NotFound(w, r)
			return
		}
		if !strings.HasPrefix(p, "/rpc/") {
			if r.Method != "GET" && r.Method != "HEAD" {
				http.Error(w, "method", 405)
				return
			}
			if p == "" {
				p = "/"
			}
			r.URL.Path = p
			assets.ServeHTTP(w, r)
			return
		}
		p = strings.TrimPrefix(p, "/rpc")
		if r.Header.Get("X-FlowLens") != "1" || !strings.HasPrefix(p, "/flowlens/") && !strings.HasPrefix(p, "/api/") || p == "/api/ws" {
			http.Error(w, "denied", 403)
			return
		}
		switch r.Method {
		case "GET", "POST", "DELETE", "PUT", "PATCH":
		default:
			http.Error(w, "method", 405)
			return
		}
		peer := r.Header.Get("X-FlowLens-Peer")
		// Only forward the path, query and body. NAS cookies and identity headers
		// must not enter the engine, captured requests or a paired device.
		r.URL.Path = p
		r.URL.RawPath = ""
		r.RequestURI = r.URL.RequestURI()
		r.Host = e.addr
		r.Header = make(http.Header)
		r.Header.Set("Content-Type", "application/json")
		if peer != "" {
			v, ok := phones.Load(uid + ":" + peer)
			if !ok {
				http.Error(w, "配对已过期", 403)
				return
			}
			if p == "/flowlens/disconnect" && r.Method == "POST" {
				phones.Delete(uid + ":" + peer)
				v.(*fnPhone).close()
				send(w, true, nil)
				return
			}
			v.(*fnPhone).serve(w, r)
			return
		}
		if p == "/flowlens/host" {
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(map[string]string{"base": "http://" + e.addr})
			return
		}
		if p == "/flowlens/claim" && r.Method == "GET" || p == "/flowlens/usb" && r.Method == "POST" {
			var phone *fnPhone
			var cleanup func()
			var err error
			if p == "/flowlens/usb" {
				phone, cleanup, err = fnUSB(w, r)
			} else {
				data := e.pairing.pending.Swap(nil)
				if data == nil {
					send(w, nil, nil)
					return
				}
				phone, err = newFnPhone(*data, false)
			}
			if err != nil {
				send(w, nil, err)
				return
			}
			handle := token()
			key := uid + ":" + handle
			phone.close = sync.OnceFunc(func() {
				phone.transport.CloseIdleConnections()
				if cleanup != nil {
					cleanup()
				}
			})
			phones.Store(key, phone)
			time.AfterFunc(30*time.Minute, func() { phones.Delete(key); phone.close() })
			send(w, map[string]string{"base": phone.base, "sha256": phone.pin, "token": handle, "api": "flowlens"}, nil)
			return
		}
		e.dispatch(w, r, false)
	})
}

type fnPhone struct {
	close          func()
	base, pin, key string
	legacy         bool
	transport      *http.Transport
}

// Only accept addresses recorded from the peer by the one-use invite listener.
// The phone generates a short-lived self-signed certificate, pinned by SHA256.
func newFnPhone(data map[string]string, usb bool) (*fnPhone, error) {
	host, port, err := net.SplitHostPort(strings.TrimPrefix(data["base"], "https://"))
	n, parseErr := strconv.ParseUint(port, 10, 16)
	if err != nil || parseErr != nil || n == 0 || !(net.ParseIP(host).IsPrivate() || usb && host == "127.0.0.1") || len(data["token"]) != 64 || len(data["sha256"]) != 64 {
		return nil, errors.New("配对地址无效")
	}
	pin := data["sha256"]
	transport := &http.Transport{TLSClientConfig: &tls.Config{MinVersion: tls.VersionTLS13, InsecureSkipVerify: true, VerifyConnection: func(s tls.ConnectionState) error {
		if len(s.PeerCertificates) > 0 {
			cert := s.PeerCertificates[0]
			digest := sha256.Sum256(cert.Raw)
			if eq(hex.EncodeToString(digest[:]), pin) && time.Now().Before(cert.NotAfter) {
				return nil
			}
		}
		return errors.New("手机证书不匹配")
	}}, ResponseHeaderTimeout: 30 * time.Second, IdleConnTimeout: 30 * time.Second}
	return &fnPhone{base: data["base"], pin: pin, key: data["token"], legacy: data["api"] != "flowlens", transport: transport}, nil
}

func (p *fnPhone) serve(w http.ResponseWriter, r *http.Request) {
	route := r.URL.RequestURI()
	if p.legacy && strings.HasPrefix(route, "/flowlens/") {
		route = "/procs/" + strings.TrimPrefix(route, "/flowlens/")
	}
	req, err := http.NewRequestWithContext(r.Context(), r.Method, p.base+route, http.MaxBytesReader(w, r.Body, 20<<20))
	if err != nil {
		http.Error(w, "地址无效", 400)
		return
	}
	req.Header.Set("Authorization", "Bearer "+p.key)
	req.Header.Set("Content-Type", "application/json")
	res, err := p.transport.RoundTrip(req)
	if err != nil {
		http.Error(w, "设备连接失败", 502)
		return
	}
	defer res.Body.Close()
	w.Header().Set("Content-Type", "application/octet-stream")
	w.WriteHeader(res.StatusCode)
	buf := make([]byte, 32768)
	for {
		n, err := res.Body.Read(buf)
		if n > 0 {
			if _, writeErr := w.Write(buf[:n]); writeErr != nil {
				return
			}
			if f, ok := w.(http.Flusher); ok {
				f.Flush()
			}
		}
		if err != nil {
			if err != io.EOF {
				panic(http.ErrAbortHandler)
			}
			return
		}
	}
}
