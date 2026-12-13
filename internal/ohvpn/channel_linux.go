//go:build !android

// Package ohvpn passes the system tunnel from VpnExtensionAbility to the
// application's Go engine. The two abilities can live in different processes.
// Only a freshly requested VPN can attach. No HTTP endpoint accepts an FD.
package ohvpn

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"regexp"
	"sync"
	"sync/atomic"
	"time"

	"golang.org/x/sys/unix"
)

type Tunnel interface {
	Attach(int) error
	Detach()
	VPNActive() bool
}

type Host struct {
	mu       sync.Mutex
	listener *net.UnixListener
	live     atomic.Pointer[link]
	core     Tunnel
	problem  string
}
type link struct {
	conn    *net.UnixConn
	seq     atomic.Uint64
	pending sync.Map
	limit   chan struct{}
}
type Query struct {
	ID           uint64
	Src, Dst     string
	Sport, Dport uint16
	Proto        int32
}
type Reply struct {
	ID   uint64
	Name string
}
type Start struct {
	Path, Nonce string
	Settings    json.RawMessage
}

// UIDs may appear in route diagnostics when the OS cannot disclose bundle
// names. They never match engine.packageNamePattern for TLS trust decisions.
var validOwner = regexp.MustCompile("^(?:[A-Za-z][A-Za-z0-9_]*(?:[.][A-Za-z][A-Za-z0-9_]*)+|UID [1-9][0-9]{0,9})$")

func (h *Host) Begin(dir string, t Tunnel, settings string) (string, error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.listener != nil || h.live.Load() != nil || t.VPNActive() {
		return "", errors.New("VPN 正在运行或等待授权")
	}
	if !json.Valid([]byte(settings)) {
		return "", errors.New("VPN 参数错误")
	}
	var random [32]byte
	if _, err := rand.Read(random[:]); err != nil {
		return "", err
	}
	path := filepath.Join(dir, "vpn-"+hex.EncodeToString(random[:8])+".sock")
	nonce := hex.EncodeToString(random[:])
	ln, err := net.ListenUnix("unixpacket", &net.UnixAddr{Name: path, Net: "unixpacket"})
	if err != nil {
		return "", fmt.Errorf("无法建立应用内 VPN 通道 %w", err)
	}
	ln.SetUnlinkOnClose(true)
	if err = os.Chmod(path, 0600); err != nil {
		ln.Close()
		return "", err
	}
	h.listener, h.core, h.problem = ln, t, ""
	ln.SetDeadline(time.Now().Add(65 * time.Second))
	b, _ := json.Marshal(Start{path, nonce, json.RawMessage(settings)})
	go h.accept(ln, nonce, b)
	return string(b), nil
}

func sameUID(c *net.UnixConn) bool {
	raw, err := c.SyscallConn()
	if err != nil {
		return false
	}
	var ok bool
	err = raw.Control(func(fd uintptr) {
		cred, err := unix.GetsockoptUcred(int(fd), unix.SOL_SOCKET, unix.SO_PEERCRED)
		ok = err == nil && cred.Uid == uint32(os.Geteuid())
	})
	return err == nil && ok
}

func readFD(c *net.UnixConn, nonce string) (int, error) {
	b := make([]byte, 256)
	oob := make([]byte, unix.CmsgSpace(4))
	n, oobn, flags, _, err := c.ReadMsgUnix(b, oob)
	if err != nil {
		return -1, err
	}
	messages, err := unix.ParseSocketControlMessage(oob[:oobn])
	if err != nil {
		return -1, err
	}
	var fds []int
	for _, msg := range messages {
		if got, e := unix.ParseUnixRights(&msg); e == nil {
			fds = append(fds, got...)
		}
	}
	if len(fds) == 0 && n > len(nonce)+1 && b[len(nonce)] == '!' && subtle.ConstantTimeCompare(b[:len(nonce)], []byte(nonce)) == 1 {
		return -1, errors.New(string(b[len(nonce)+1 : n]))
	}
	if flags&(unix.MSG_TRUNC|unix.MSG_CTRUNC) != 0 || subtle.ConstantTimeCompare(b[:n], []byte(nonce)) != 1 || len(fds) != 1 || fds[0] <= 0 {
		for _, fd := range fds {
			unix.Close(fd)
		}
		return -1, errors.New("VPN 授权已过期或未返回设备")
	}
	unix.CloseOnExec(fds[0])
	return fds[0], nil
}
func (h *Host) accept(ln *net.UnixListener, nonce string, config []byte) {
	conn, err := ln.AcceptUnix()
	if err == nil {
		defer conn.Close()
		if !sameUID(conn) {
			err = errors.New("VPN 进程身份不符")
		}
	}
	fd := -1
	if err == nil {
		conn.SetDeadline(time.Now().Add(20 * time.Second))
		if _, err = conn.Write(config); err == nil {
			fd, err = readFD(conn, nonce)
		}
		conn.SetDeadline(time.Time{})
	}
	h.mu.Lock()
	if h.listener != ln {
		h.mu.Unlock()
		if fd >= 0 {
			unix.Close(fd)
		}
		return
	}
	ln.Close()
	h.listener = nil
	if err == nil {
		err = h.core.Attach(fd)
	}
	if err != nil {
		h.problem = "VPN 连接失败 " + err.Error()
		h.mu.Unlock()
		return
	}
	l := &link{conn: conn, limit: make(chan struct{}, 32)}
	h.live.Store(l)
	h.mu.Unlock()
	// The extension closes its end on revoke or destruction. A disappeared
	// extension cannot leave an old tunnel or answer a new session's queries.
	defer func() {
		h.mu.Lock()
		defer h.mu.Unlock()
		if h.live.CompareAndSwap(l, nil) {
			h.core.Detach()
		}
	}()
	buf := make([]byte, 1024)
	for {
		n, err := conn.Read(buf)
		if err != nil {
			return
		}
		var r Reply
		if json.Unmarshal(buf[:n], &r) != nil || len(r.Name) > 255 {
			continue
		}
		if out, ok := l.pending.LoadAndDelete(r.ID); ok {
			if !validOwner.MatchString(r.Name) {
				r.Name = ""
			}
			out.(chan string) <- r.Name
		}
	}
}

func (h *Host) Stop() {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.listener != nil {
		h.listener.Close()
		h.listener = nil
	}
	if l := h.live.Swap(nil); l != nil {
		l.conn.Close()
		h.core.Detach()
	}
	h.problem = ""
}
func (h *Host) State() string {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.problem != "" {
		return h.problem
	}
	if h.listener != nil {
		return "pending"
	}
	if l := h.live.Load(); l != nil {
		if h.core.VPNActive() {
			return "active"
		}
		h.live.Store(nil)
		l.conn.Close()
	}
	return "off"
}

func (h *Host) Resolve(src, dst string, proto int32) string {
	l := h.live.Load()
	if l == nil || (proto != 6 && proto != 17) {
		return ""
	}
	a, err := netip.ParseAddrPort(src)
	if err != nil || a.Port() == 0 {
		return ""
	}
	b, err := netip.ParseAddrPort(dst)
	if err != nil || b.Port() == 0 {
		return ""
	}
	select {
	case l.limit <- struct{}{}:
	default:
		return ""
	}
	defer func() { <-l.limit }()
	id := l.seq.Add(1)
	q, _ := json.Marshal(Query{id, a.Addr().String(), b.Addr().String(), a.Port(), b.Port(), proto})
	out := make(chan string, 1)
	l.pending.Store(id, out)
	defer l.pending.Delete(id)
	l.conn.SetWriteDeadline(time.Now().Add(80 * time.Millisecond))
	if _, err = l.conn.Write(q); err != nil {
		return ""
	}
	select {
	case name := <-out:
		return name
	case <-time.After(150 * time.Millisecond):
		return ""
	}
}

// Extension lives inside the OS-managed VPN ability. Negotiate directly
// with the app after OS approval. Only send the system the ability identity,
// so no route list or nonce needs to survive a Want round trip.
type Extension struct{ conn atomic.Pointer[net.UnixConn] }

var socketName = regexp.MustCompile("^vpn-[0-9a-f]{16}[.]sock$")

func (e *Extension) Open(dir string) (string, error) {
	if !filepath.IsAbs(dir) || filepath.Clean(dir) != dir {
		return "", errors.New("应用目录无效")
	}
	files, err := os.ReadDir(dir)
	if err != nil {
		return "", err
	}
	for _, file := range files {
		if !socketName.MatchString(file.Name()) || file.Type()&os.ModeSocket == 0 {
			continue
		}
		path := filepath.Join(dir, file.Name())
		c, err := net.DialUnix("unixpacket", nil, &net.UnixAddr{Name: path, Net: "unixpacket"})
		if err != nil {
			continue
		}
		if !sameUID(c) || !e.conn.CompareAndSwap(nil, c) {
			c.Close()
			continue
		}
		c.SetReadDeadline(time.Now().Add(3 * time.Second))
		buf := make([]byte, 65536)
		n, err := c.Read(buf)
		c.SetReadDeadline(time.Time{})
		var q Start
		if err == nil && json.Unmarshal(buf[:n], &q) == nil && len(q.Nonce) == 64 && q.Path == path {
			return string(buf[:n]), nil
		}
		e.Close()
	}
	return "", errors.New("没有等待授权的 VPN 会话")
}

func (e *Extension) Fail(nonce, message string) error {
	c := e.conn.Load()
	if c == nil || len(nonce) != 64 {
		return errors.New("无效的 VPN 会话")
	}
	if len(message) == 0 || len(message) > 180 {
		message = "系统未创建 VPN 设备"
	}
	_, err := c.Write([]byte(nonce + "!" + message))
	return err
}

func (e *Extension) Join(nonce string, fd int) error {
	if fd <= 0 {
		return errors.New("无效的 VPN 文件描述符")
	}
	defer unix.Close(fd) // sendmsg duplicates the descriptor into the engine.
	c := e.conn.Load()
	if c == nil || len(nonce) != 64 {
		return errors.New("无效的 VPN 会话")
	}
	if _, _, err := c.WriteMsgUnix([]byte(nonce), unix.UnixRights(fd), nil); err != nil {
		e.Close()
		return err
	}
	return nil
}
func (e *Extension) Next(reply string) string {
	c := e.conn.Load()
	if c == nil {
		return ""
	}
	if reply != "" {
		if _, err := c.Write([]byte(reply)); err != nil {
			return ""
		}
	}
	b := make([]byte, 1024)
	n, err := c.Read(b)
	if err != nil {
		return ""
	}
	return string(b[:n])
}
func (e *Extension) Close() {
	if c := e.conn.Swap(nil); c != nil {
		c.Close()
	}
}
