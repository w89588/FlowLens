//go:build linux && !android && ohos

// The private method channel transfers the engine endpoint to our Flutter
// isolate, just as the Android host does. It is never returned via an intent,
// a shared file or a public listening address.
package main

/*
#cgo LDFLAGS: -lace_napi.z
*/
import "C"

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"

	"github.com/mintfog/sniffy/flowlens/engine"
	"github.com/mintfog/sniffy/flowlens/internal/ohvpn"
)

var host struct {
	sync.Mutex
	core *engine.Engine
	dir  string
	vpn  ohvpn.Host
}
var extension ohvpn.Extension

type networkIPs struct{ Lan, All string }

var localIPs atomic.Pointer[networkIPs]

func addresses(lanOnly bool) string {
	if ips := localIPs.Load(); ips != nil {
		if lanOnly {
			return ips.Lan
		}
		return ips.All
	}
	return ""
}

func invoke(action, payload string) (string, error) {
	// Never hold the UI host lock while waiting for the extension IPC peer.
	switch action {
	case "open":
		return extension.Open(payload)
	case "join":
		var q struct {
			Nonce string
			FD    int
		}
		if json.Unmarshal([]byte(payload), &q) != nil {
			return "", errors.New("VPN 传参失败")
		}
		return "", extension.Join(q.Nonce, q.FD)
	case "fail":
		var q struct{ Nonce, Code string }
		if json.Unmarshal([]byte(payload), &q) != nil {
			return "", errors.New("VPN 传参失败")
		}
		return "", extension.Fail(q.Nonce, q.Code)
	case "next":
		return extension.Next(payload), nil
	case "leave":
		extension.Close()
		return "", nil
	}
	host.Lock()
	defer host.Unlock()
	if action == "start" {
		if host.core == nil {
			var q struct {
				Dir      string
				Material []byte
			}
			if json.Unmarshal([]byte(payload), &q) != nil {
				return "", errors.New("启动参数无效")
			}
			defer clear(q.Material)
			if err := engine.ConfigureHarmonyKeys(q.Material); err != nil {
				return "", err
			}
			payload = q.Dir
			if !filepath.IsAbs(payload) || filepath.Clean(payload) != payload {
				return "", errors.New("应用目录无效")
			}
			for k, v := range map[string]string{"HOME": payload, "TMPDIR": payload, "SSL_CERT_DIR": "/etc/security/certificates"} {
				if err := os.Setenv(k, v); err != nil {
					return "", err
				}
			}
			engine.SetResolver(host.vpn.Resolve)
			engine.SetLocalIPs(addresses)
			core, err := engine.New(payload)
			if err != nil {
				return "", err
			}
			host.core, host.dir = core, payload
			core.StartReleaseChecks()
		}
		return host.core.Endpoint(), nil
	}
	if host.core == nil {
		return "", errors.New("内核尚未启动")
	}
	switch action {
	case "prepare":
		cfg, err := host.core.TunSettings()
		if err != nil {
			return "", err
		}
		_, err = host.vpn.Begin(host.dir, host.core, cfg)
		return "", err
	case "state":
		return host.vpn.State(), nil
	case "stopVpn":
		host.vpn.Stop()
		return "", nil
	case "network":
		var q struct {
			Kind, Gateway, DNS, Lan, All string
			Online                       bool
			Revision                     uint32
		}
		if json.Unmarshal([]byte(payload), &q) != nil {
			return "", errors.New("网络状态无效")
		}
		// Only the digest of the default gateway reaches scene storage. A
		// gateway is not unique, so the match must always be confirmed manually.
		scene := ""
		if q.Gateway != "" {
			digest := sha256.Sum256([]byte(q.Kind + "\x00" + q.Gateway))
			scene = "m" + hex.EncodeToString(digest[:])
		}
		localIPs.Store(&networkIPs{q.Lan, q.All})
		host.core.UpdateUnderlay(q.Kind, q.Online, q.DNS, int32(q.Revision), scene)
		return "", nil
	}
	return "", errors.New("不支持的本机操作")
}

//export FlowLensInvoke
func FlowLensInvoke(action, payload *C.char) *C.char {
	value, err := invoke(C.GoString(action), C.GoString(payload))
	reply := struct {
		Value string
		Error string
	}{Value: value}
	if err != nil {
		reply.Error = err.Error()
	}
	b, _ := json.Marshal(reply)
	return C.CString(string(b))
}
func main() {}
