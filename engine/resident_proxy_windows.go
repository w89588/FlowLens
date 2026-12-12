package engine

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"unsafe"

	"github.com/mintfog/sniffy/internal/sysproxy"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const internetSettings = `Software\Microsoft\Windows\CurrentVersion\Internet Settings`
const savedProxyFile = "previous-proxy.json"
const proxyBypass = "localhost;127.0.0.1;<local>"
const autoDetectLegacy = "ProcsAutoDetect"

// First three fields also read 0.3 journals. The journal is written before the
// first mutation and kept until the last restoration step succeeds.
type previousProxy struct {
	Port       int
	Enabled    *uint64
	Values     map[string]*string
	Types      map[string]uint32 `json:",omitempty"`
	AutoDetect *bool             `json:",omitempty"`
	Version    int               `json:",omitempty"`
}

func (p previousProxy) fingerprint() string {
	p.Port = 0
	p.Version = 0
	b, _ := json.Marshal(p)
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}

type proxyStore interface {
	read() (previousProxy, error)
	assign(name string, p previousProxy) error
	refresh()
}

type systemProxyStore struct{}

func (e *Engine) proxyStore() proxyStore {
	if e.platform.proxy != nil {
		return e.platform.proxy
	}
	return systemProxyStore{}
}

func (systemProxyStore) read() (previousProxy, error) {
	p := previousProxy{Version: 2, Values: map[string]*string{}, Types: map[string]uint32{}}
	k, err := registry.OpenKey(registry.CURRENT_USER, internetSettings, registry.QUERY_VALUE)
	if err != nil {
		return p, err
	}
	defer k.Close()
	if v, t, err := k.GetIntegerValue("ProxyEnable"); err == nil {
		if t != registry.DWORD {
			return p, errors.New("ProxyEnable 类型无效")
		}
		p.Enabled = &v
	} else if !errors.Is(err, registry.ErrNotExist) {
		return p, err
	}
	for _, name := range []string{"ProxyServer", "ProxyOverride", "AutoConfigURL"} {
		v, t, err := k.GetStringValue(name)
		if errors.Is(err, registry.ErrNotExist) {
			p.Values[name] = nil
			continue
		}
		if err != nil {
			return p, err
		}
		p.Values[name] = &v
		p.Types[name] = t
	}
	// Query the user preference, not the result of the last WPAD lookup.
	if flags, err := wininetFlags(nil); err == nil {
		auto := flags&8 != 0
		p.AutoDetect = &auto
	}
	return p, nil
}

func (s systemProxyStore) assign(name string, p previousProxy) error {
	if name == "AutoDetect" {
		if p.AutoDetect == nil {
			return nil
		}
		s.refresh()
		flags, err := wininetFlags(nil)
		if err != nil {
			return err
		}
		if *p.AutoDetect {
			flags |= 8
		} else {
			flags &^= 8
		}
		_, err = wininetFlags(&flags)
		return err
	}
	k, err := registry.OpenKey(registry.CURRENT_USER, internetSettings, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	switch name {
	case "ProxyEnable":
		if p.Enabled != nil {
			return k.SetDWordValue(name, uint32(*p.Enabled))
		}
	case "ProxyServer", "ProxyOverride", "AutoConfigURL":
		if v := p.Values[name]; v != nil {
			if p.Types[name] == registry.EXPAND_SZ {
				return k.SetExpandStringValue(name, *v)
			}
			return k.SetStringValue(name, *v)
		}
	case autoDetectLegacy:
	default:
		return errors.New("未知代理值")
	}
	err = k.DeleteValue(name)
	if errors.Is(err, registry.ErrNotExist) {
		return nil
	}
	return err
}

var internetLibrary = windows.NewLazySystemDLL("wininet.dll")
var setInternetOption = internetLibrary.NewProc("InternetSetOptionW")
var readInternetOption = internetLibrary.NewProc("InternetQueryOptionW")

func (systemProxyStore) refresh() {
	setInternetOption.Call(0, 39, 0, 0)
	setInternetOption.Call(0, 37, 0, 0)
}

// INTERNET_PER_CONN_OPTIONW flags are updated independently of the proxy and
// PAC values. Passing nil only reads INTERNET_PER_CONN_FLAGS_UI.
func wininetFlags(write *uint32) (uint32, error) {
	type option struct {
		key   uint32
		value uint64
	}
	type list struct {
		size          uint32
		conn          *uint16
		count, failed uint32
		entry         *option
	}
	opt := option{key: 10}
	info := list{count: 1, entry: &opt}
	info.size = uint32(unsafe.Sizeof(info))
	if write != nil {
		opt.key, opt.value = 1, uint64(*write)
		if r, _, err := setInternetOption.Call(0, 75, uintptr(unsafe.Pointer(&info)), uintptr(info.size)); r == 0 {
			return 0, err
		}
	} else {
		n := info.size
		if r, _, err := readInternetOption.Call(0, 75, uintptr(unsafe.Pointer(&info)), uintptr(unsafe.Pointer(&n))); r == 0 {
			return 0, err
		}
	}
	return uint32(opt.value), nil
}

func legacyAutoDetect() (bool, error) {
	k, err := registry.OpenKey(registry.CURRENT_USER, internetSettings, registry.QUERY_VALUE)
	if err != nil {
		return false, err
	}
	defer k.Close()
	mark, _, err := k.GetIntegerValue(autoDetectLegacy)
	if errors.Is(err, registry.ErrNotExist) {
		return false, nil
	}
	return mark == 1, err
}

func proxyClaim(port int) previousProxy {
	one := uint64(1)
	auto := false
	server := fmt.Sprintf("127.0.0.1:%d", port)
	bypass := proxyBypass
	return previousProxy{Port: port, Enabled: &one, AutoDetect: &auto, Values: map[string]*string{"ProxyServer": &server, "ProxyOverride": &bypass, "AutoConfigURL": nil}}
}

func sameProxyValue[T comparable](a, b *T) bool {
	if a == nil || b == nil {
		return a == b
	}
	return *a == *b
}
func matchesProxyField(a, b previousProxy, name string) bool {
	switch name {
	case "ProxyEnable":
		return sameProxyValue(a.Enabled, b.Enabled)
	case "AutoDetect":
		return sameProxyValue(a.AutoDetect, b.AutoDetect)
	default:
		return sameProxyValue(a.Values[name], b.Values[name])
	}
}

func (e *Engine) proxyFingerprint() (string, error) {
	p, err := e.proxyStore().read()
	if err != nil {
		return "", err
	}
	return p.fingerprint(), nil
}

func (e *Engine) checkSystemOwnership() (bool, error) {
	if !e.platform.system {
		return false, nil
	}
	p, err := e.proxyStore().read()
	if err != nil {
		return false, err
	}
	claim := proxyClaim(int(e.proxyPort.Load()))
	return matchesProxyField(p, claim, "ProxyServer") && matchesProxyField(p, claim, "ProxyEnable") && matchesProxyField(p, claim, "AutoConfigURL"), nil
}

var errInvalidJournal = errors.New("系统代理恢复记录已损坏")

func (e *Engine) readJournal() (previousProxy, error) {
	var prev previousProxy
	b, err := os.ReadFile(filepath.Join(e.home, savedProxyFile))
	if err != nil {
		return prev, err
	}
	if json.Unmarshal(b, &prev) != nil || prev.Port <= 0 || prev.Port > 65535 || (prev.Version != 0 && prev.Version != 2) {
		return prev, errInvalidJournal
	}
	for _, name := range []string{"ProxyServer", "ProxyOverride", "AutoConfigURL"} {
		if _, ok := prev.Values[name]; !ok {
			return prev, errInvalidJournal
		}
	}
	return prev, nil
}

// A broken record contains no trustworthy endpoint or previous values. Only
// quarantine it once both manual proxy and PAC are verifiably disabled. Never
// derive replacement registry values from damaged data or erase the original.
func (e *Engine) quarantineJournal() error {
	cur, err := e.proxyStore().read()
	if err != nil {
		return errors.Join(errInvalidJournal, err)
	}
	if cur.Enabled != nil && *cur.Enabled != 0 || cur.Values["AutoConfigURL"] != nil && strings.TrimSpace(*cur.Values["AutoConfigURL"]) != "" {
		return errors.New("代理恢复记录损坏，无法确认当前代理归属。请在 Windows 网络设置中确认并关闭手动代理和设置脚本后重试")
	}
	path := filepath.Join(e.home, savedProxyFile)
	if err := os.Rename(path, path+".damaged-"+token()[:16]); err != nil {
		return errors.Join(errInvalidJournal, err)
	}
	e.platform.system = false
	e.resident.displaced = true
	e.resident.quarantined = true
	e.resident.message = "代理恢复记录损坏，已隔离原件。Windows 手动代理和设置脚本已关闭，未执行自动接管。"
	return nil
}

func (e *Engine) releaseSystem() error {
	prev, err := e.readJournal()
	if errors.Is(err, errInvalidJournal) {
		return e.quarantineJournal()
	}
	if errors.Is(err, os.ErrNotExist) && !e.platform.system {
		return nil
	}
	if err != nil {
		return err
	}
	store := e.proxyStore()
	defer store.refresh()
	expected := proxyClaim(prev.Port)
	// 0.3 wrapped an existing PAC in a local PAC URL instead of removing it.
	legacyMark := false
	if prev.Version == 0 {
		if _, native := store.(systemProxyStore); native {
			legacyMark, err = legacyAutoDetect()
			if err != nil {
				return err
			}
			if legacyMark {
				prev.AutoDetect = &legacyMark
			}
		}
	}
	// Restore the server last. On any failure the server remains a stable
	// ownership marker, even after ProxyEnable or PAC has already been restored.
	for _, key := range []string{"AutoDetect", "AutoConfigURL", "ProxyOverride", "ProxyEnable", "ProxyServer"} {
		cur, err := store.read()
		if err != nil {
			return err
		}
		if !matchesProxyField(cur, expected, "ProxyServer") {
			if !matchesProxyField(cur, prev, "ProxyServer") {
				e.resident.displaced = true
			}
			break
		}
		if key == "AutoDetect" {
			if prev.AutoDetect == nil {
				continue
			}
			if cur.AutoDetect == nil {
				return errors.New("无法读取 Windows 自动检测状态")
			}
		}
		if matchesProxyField(cur, prev, key) {
			continue
		}
		owned := matchesProxyField(cur, expected, key)
		if key == "AutoConfigURL" && prev.Version == 0 {
			if v := cur.Values[key]; v != nil {
				prefix := sysproxy.PACURL("127.0.0.1", prev.Port, "")
				owned = (*v == prefix || strings.HasPrefix(*v, prefix+"?prev="))
			}
		}
		if !owned {
			e.resident.displaced = true
			continue
		}
		if err := store.assign(key, prev); err != nil {
			return fmt.Errorf("恢复 %s 失败 %w", key, err)
		}
	}
	if legacyMark {
		if err := store.assign(autoDetectLegacy, prev); err != nil {
			return err
		}
	}
	e.platform.system = false
	return os.Remove(filepath.Join(e.home, savedProxyFile))
}

func (e *Engine) setSystem(on bool) error {
	if !on {
		err := e.releaseSystem()
		e.resident.recovery = err != nil
		if err != nil {
			e.resident.recoveryError = fmt.Sprintf("系统代理未恢复，请检查 Windows 网络设置并重试。%v", err)
			return errors.New(e.resident.recoveryError)
		}
		e.resident.recoveryError = ""
		return nil
	}
	if e.platform.system && !e.resident.recovery {
		return nil
	}
	if e.listener == nil {
		return errors.New("请先启动代理")
	}
	// Never replace an unfinished journal with a snapshot of our own settings.
	if err := e.setSystem(false); err != nil {
		return err
	}
	store := e.proxyStore()
	prev, err := store.read()
	if err != nil {
		return err
	}
	prev.Port = int(e.proxyPort.Load())
	prev.Version = 2
	claim := proxyClaim(prev.Port)
	if err := e.storePreference(savedProxyFile, prev); err != nil {
		return fmt.Errorf("无法保存原系统代理 %w", err)
	}
	e.resident.displaced = false
	e.resident.systemFingerprint = prev.fingerprint()
	for _, key := range []string{"ProxyServer", "ProxyOverride", "AutoConfigURL", "ProxyEnable", "AutoDetect"} {
		if key == "AutoDetect" && prev.AutoDetect == nil {
			continue
		}
		if matchesProxyField(prev, claim, key) {
			continue
		}
		cur, readErr := store.read()
		if readErr != nil {
			err = readErr
			break
		}
		if !matchesProxyField(cur, prev, key) || (key != "ProxyServer" && !matchesProxyField(cur, claim, "ProxyServer")) {
			err = errors.New("系统代理已被其他程序修改，取消接管")
			break
		}
		if err = store.assign(key, claim); err != nil {
			break
		}
	}
	if err != nil {
		return errors.Join(err, e.setSystem(false))
	}
	store.refresh()
	e.platform.system = true
	return nil
}
