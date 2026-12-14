package engine

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"

	"github.com/metacubex/mihomo/adapter/inbound"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/listener/auth"
	LC "github.com/metacubex/mihomo/listener/config"
	"github.com/metacubex/mihomo/listener/mixed"
	"github.com/metacubex/mihomo/listener/socks"
	"github.com/metacubex/mihomo/tunnel"
)

const (
	themeFile          = "theme.json"
	lanFile            = "lan.json"
	mainSidebarFile    = "sidebar-main.json"
	captureSidebarFile = "sidebar-capture.json"
)

type sidebarPrefs struct {
	Main    bool `json:"sidebarCollapsed"`
	Capture bool `json:"captureSidebarCollapsed"`
}

func themeMode(v string) string {
	if v == "dark" || v == "light" {
		return v
	}
	return "system"
}

func readTheme(home string) string {
	var mode string
	if b, err := os.ReadFile(filepath.Join(home, themeFile)); err == nil && json.Unmarshal(b, &mode) == nil {
		return themeMode(mode)
	}
	return "system"
}

func readBoolPreference(home, file string) bool {
	var value bool
	b, err := os.ReadFile(filepath.Join(home, file))
	return err == nil && json.Unmarshal(b, &value) == nil && value
}

func readLAN(home string) bool {
	return readBoolPreference(home, lanFile)
}

func readSidebar(home string) sidebarPrefs {
	return sidebarPrefs{
		Main:    readBoolPreference(home, mainSidebarFile),
		Capture: readBoolPreference(home, captureSidebarFile),
	}
}

func (e *Engine) devicePreference(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "POST required", http.StatusMethodNotAllowed)
		return
	}
	decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 512))
	decoder.DisallowUnknownFields()
	if r.URL.Path == "/flowlens/sidebar" {
		var cmd struct {
			Window    string
			Collapsed *bool
		}
		if decoder.Decode(&cmd) != nil || decoder.Decode(&struct{}{}) != io.EOF || cmd.Collapsed == nil ||
			(cmd.Window != "main" && cmd.Window != "capture") {
			send(w, nil, errors.New("请指定主窗口或抓包窗口及侧栏折叠状态"))
			return
		}
		// Each window writes only its own file. Never overwrite the other
		// window's choice with a snapshot from an earlier status request.
		e.mu.Lock()
		file, target := mainSidebarFile, &e.sidebar.Main
		if cmd.Window == "capture" {
			file, target = captureSidebarFile, &e.sidebar.Capture
		}
		err := e.storePreference(file, *cmd.Collapsed)
		if err == nil {
			*target = *cmd.Collapsed
		} else {
			err = errors.New("侧栏状态未保存，请检查数据目录权限和空间")
		}
		result := e.sidebar
		e.mu.Unlock()
		send(w, result, err)
		return
	}
	if r.URL.Path == "/flowlens/theme" {
		var cmd struct{ Mode string }
		if decoder.Decode(&cmd) != nil || decoder.Decode(&struct{}{}) != io.EOF || themeMode(cmd.Mode) != cmd.Mode {
			send(w, nil, errors.New("请选择跟随系统、浅色或深色主题"))
			return
		}
		e.mu.Lock()
		err := e.storePreference(themeFile, cmd.Mode)
		if err == nil {
			e.theme = cmd.Mode
		} else {
			err = errors.New("主题未保存，请检查数据目录权限和空间")
		}
		e.mu.Unlock()
		send(w, map[string]string{"theme": cmd.Mode}, err)
		return
	}
	var cmd struct{ Enabled *bool }
	if decoder.Decode(&cmd) != nil || decoder.Decode(&struct{}{}) != io.EOF || cmd.Enabled == nil {
		send(w, nil, errors.New("请明确选择是否允许局域网使用代理"))
		return
	}
	e.mu.Lock()
	err := e.changeLAN(*cmd.Enabled, bindProxySockets)
	result := map[string]bool{"preferredLan": e.preferredLAN, "lan": e.lanActive()}
	e.mu.Unlock()
	send(w, result, err)
}

func proxySourcePrefixes() []netip.Prefix {
	return []netip.Prefix{
		netip.MustParsePrefix("127.0.0.0/8"), netip.MustParsePrefix("::1/128"),
		netip.MustParsePrefix("10.0.0.0/8"), netip.MustParsePrefix("172.16.0.0/12"),
		netip.MustParsePrefix("192.168.0.0/16"),
	}
}

// RawAddress is the exact requested bind address of a successfully created
// listener. Unlike platform-specific wildcard representations it is stable.
func (e *Engine) lanActive() bool {
	if e.listener == nil {
		return false
	}
	host, _, err := net.SplitHostPort(e.listener.RawAddress())
	return err == nil && (host == "0.0.0.0" || host == "::")
}

// Bind both transports before either begins forwarding. The same default
// inbound configuration and source allowlist are used as mixed.New/NewUDP.
type boundProxySockets struct {
	tcp net.Listener
	udp net.PacketConn
}

func (b boundProxySockets) Listen(context.Context, string, string) (net.Listener, error) {
	return b.tcp, nil
}
func (b boundProxySockets) ListenPacket(context.Context, string, string) (net.PacketConn, error) {
	return b.udp, nil
}

type proxyBinder func(port int, lan bool, persist func() error) (C.Listener, C.Listener, error)

func bindProxySockets(port int, lan bool, persist func() error) (C.Listener, C.Listener, error) {
	return bindProxyWithConfig(inbound.NewListenConfig(), port, lan, persist)
}

func bindProxyWithConfig(lc C.InboundListenConfig, port int, lan bool, persist func() error) (C.Listener, C.Listener, error) {
	host := "127.0.0.1"
	if lan {
		host = "0.0.0.0"
	}
	addr := net.JoinHostPort(host, strconv.Itoa(port))
	tcp, err := lc.Listen(context.Background(), "tcp4", addr)
	if err != nil {
		return nil, nil, fmt.Errorf("TCP 端口 %d 无法监听，请检查端口占用或更换端口", port)
	}
	udp, err := lc.ListenPacket(context.Background(), "udp4", addr)
	if err != nil {
		_ = tcp.Close()
		return nil, nil, fmt.Errorf("UDP 端口 %d 无法监听，请检查端口占用或更换端口", port)
	}
	if persist != nil {
		if err = persist(); err != nil {
			_ = tcp.Close()
			_ = udp.Close()
			return nil, nil, err
		}
	}
	c := LC.AuthServer{Enable: true, Listen: addr, AuthStore: auth.Default}
	sockets := boundProxySockets{tcp, udp}
	l, err := mixed.NewWithConfig(c, sockets, tunnel.Tunnel)
	if err != nil {
		_ = tcp.Close()
		_ = udp.Close()
		return nil, nil, errors.New("无法初始化混合代理监听")
	}
	u, err := socks.NewUDPWithConfig(c, sockets, tunnel.Tunnel)
	if err != nil {
		_ = l.Close()
		_ = udp.Close()
		return nil, nil, errors.New("无法初始化 UDP 监听")
	}
	return l, u, nil
}

func (e *Engine) closeProxySockets() {
	if e.listener != nil {
		_ = e.listener.Close()
		e.listener = nil
	}
	if e.udp != nil {
		_ = e.udp.Close()
		e.udp = nil
	}
}

// Engine.mu serializes listener handoff, startup and preference writes. Do not
// run the stop/start lifecycle here: TUN, system proxy, capture, accepted
// connections and the original proxy start time all belong to the user.
func (e *Engine) changeLAN(enabled bool, bind proxyBinder) error {
	save := func(v bool) error {
		if e.preferredLAN == v {
			return nil
		}
		if err := e.storePreference(lanFile, v); err != nil {
			return errors.New("局域网设置未保存，请检查数据目录权限和空间")
		}
		e.preferredLAN = v
		return nil
	}
	old, previous := e.lanActive(), e.preferredLAN
	if e.listener == nil || old == enabled {
		return save(enabled)
	}
	port := int(e.proxyPort.Load())
	e.closeProxySockets()
	tcp, udp, err := bind(port, enabled, func() error { return save(enabled) })
	if err == nil {
		e.listener, e.udp = tcp, udp
		return nil
	}
	// Binding a wildcard conflicts with a loopback listener on the same
	// port. If the requested pair cannot be bound, re-open the old pair.
	rollback := save(previous)
	tcp, udp, retryErr := bind(port, old, nil)
	if retryErr != nil {
		e.proxyPort.Store(0)
		e.warning = fmt.Sprintf("代理端口 %d 恢复失败，请检查端口占用并重新启动代理。TUN 与系统代理设置未改动", port)
		return errors.Join(err, rollback, errors.New(e.warning))
	}
	e.listener, e.udp = tcp, udp
	return errors.Join(fmt.Errorf("%w，已恢复原监听范围", err), rollback)
}
