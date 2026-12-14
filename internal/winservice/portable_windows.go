package winservice

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unsafe"

	tun "github.com/metacubex/sing-tun"
	winio "github.com/tailscale/go-winio"
	"golang.org/x/sys/windows"
)

const portableBinary = "flowlens-tun.exe"
const portablePipe = "\\\\.\\pipe\\FlowLens.Session."

// Linked into the portable core by build.ps1. A development build without
// this digest cannot elevate anything from a user-writable directory.
var portableDigest string
var promptPending atomic.Bool
var errHelper = errors.New("便携版 TUN 程序缺失或校验失败，请重新完整解压同版本的 Windows 便携包")
var errSession = errors.New("无法确认临时 TUN 进程，请关闭其他实例并重新开启 TUN")

// Portable never falls back from an untrusted installation to a UAC prompt.
func Portable() bool {
	exe, err := os.Executable()
	dir, de := runtimeDirectory()
	if err != nil || de != nil || !strings.EqualFold(filepath.Base(exe), clientBinary) || strings.EqualFold(filepath.Dir(exe), dir) {
		return false
	}
	app, err := os.Stat(filepath.Join(filepath.Dir(exe), "FlowLens.exe"))
	return err == nil && app.Mode().IsRegular()
}

// Pin the actual version directory behind Scoop's "current" junction and
// each of its ancestors against rename. No write/delete sharing for the EXE.
func pinFile(path string, directory bool) (*os.File, error) {
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return nil, err
	}
	access, share := uint32(windows.GENERIC_READ), uint32(windows.FILE_SHARE_READ)
	if directory {
		access = windows.FILE_READ_ATTRIBUTES
		share |= windows.FILE_SHARE_WRITE
	}
	h, err := windows.CreateFile(name, access, share, nil, windows.OPEN_EXISTING, windows.FILE_FLAG_BACKUP_SEMANTICS|windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)
	if err != nil {
		return nil, err
	}
	var info windows.ByHandleFileInformation
	if windows.GetFileInformationByHandle(h, &info) != nil || !validAttributes(info.FileAttributes, info.NumberOfLinks, directory) {
		windows.CloseHandle(h)
		return nil, errHelper
	}
	return os.NewFile(uintptr(h), path), nil
}

func withPinnedHelper(dir, digest string, launch func(string) error) error {
	dir, err := filepath.EvalSymlinks(dir)
	if err != nil || !filepath.IsAbs(dir) || len(filepath.VolumeName(dir)) != 2 || !validDigest(digest) {
		return errHelper
	}
	root, _ := windows.UTF16PtrFromString(dir[:3])
	if drive := windows.GetDriveType(root); drive != windows.DRIVE_FIXED && drive != windows.DRIVE_REMOVABLE {
		return errHelper
	}
	var dirs []string
	for d := dir; d != filepath.Dir(d); d = filepath.Dir(d) {
		dirs = append(dirs, d)
	}
	for i := len(dirs) - 1; i >= 0; i-- {
		f, err := pinFile(dirs[i], true)
		if err != nil {
			return errHelper
		}
		defer f.Close()
	}
	path := filepath.Join(dir, portableBinary)
	f, err := pinFile(path, false)
	if err != nil {
		return errHelper
	}
	defer f.Close()
	if checkDigest(f, digest) != nil {
		return errHelper
	}
	return launch(path)
}

// Only fixed-format session identifiers cross UAC. No commands, user data
// paths, policy, plugins or service-management arguments are accepted.
func portableInfo(file, id string) (*shellExecuteInfo, error) {
	sys, err := windows.GetSystemDirectory()
	if err != nil || !validSessionID(id) || !filepath.IsAbs(file) || filepath.Base(file) != portableBinary {
		return nil, errHelper
	}
	prog, err := windows.UTF16PtrFromString(file)
	if err != nil {
		return nil, errHelper
	}
	verb, _ := windows.UTF16PtrFromString("runas")
	cwd, _ := windows.UTF16PtrFromString(sys)
	args, _ := windows.UTF16PtrFromString(fmt.Sprintf("--session %d %s", os.Getpid(), id))
	return &shellExecuteInfo{size: uint32(unsafe.Sizeof(shellExecuteInfo{})), mask: seeMaskNoCloseProcess | seeMaskNoAsync | seeMaskFlagNoUI, verb: verb, file: prog, parameters: args, directory: cwd, show: windows.SW_HIDE}, nil
}

func validSessionID(id string) bool {
	b, err := hex.DecodeString(id)
	return err == nil && len(b) == 32 && hex.EncodeToString(b) == id
}

// The core owns the one-use pipe. The returned process handle is retained
// until the device closes so the helper PID cannot be recycled.
type sessionConn struct {
	net.Conn
	child windows.Handle
	once  sync.Once
}

func (s *sessionConn) Close() error {
	s.once.Do(func() {
		s.Conn.Close()
		windows.WaitForSingleObject(s.child, 3000)
		windows.CloseHandle(s.child)
	})
	return nil
}

func listenSession(id string) (net.Listener, error) {
	owner, err := tokenOwner(windows.GetCurrentProcessToken())
	if err != nil || !validSessionID(id) {
		return nil, errSession
	}
	acl := "D:P(D;;GA;;;NU)(A;;GA;;;" + owner + ")(A;;0x12019b;;;BA)"
	return winio.ListenPipe(portablePipe+id, &winio.PipeConfig{SecurityDescriptor: acl, InputBufferSize: 256 << 10, OutputBufferSize: 256 << 10})
}

func sessionPeer(c net.Conn, pid uint32, client bool) bool {
	h, err := pipeHandle(c)
	if err != nil || pid == 0 {
		return false
	}
	var got uint32
	if client {
		err = windows.GetNamedPipeClientProcessId(h, &got)
	} else {
		err = windows.GetNamedPipeServerProcessId(h, &got)
	}
	return err == nil && got == pid
}

func requestSession(ctx context.Context) (net.Conn, error) {
	exe, err := os.Executable()
	if err != nil || !Portable() {
		return nil, errHelper
	}
	var random [32]byte
	rand.Read(random[:])
	id := hex.EncodeToString(random[:])
	listener, err := listenSession(id)
	if err != nil {
		return nil, errSession
	}
	defer listener.Close()
	var child windows.Handle
	err = withPinnedHelper(filepath.Dir(exe), portableDigest, func(path string) error {
		info, err := portableInfo(path, id)
		if err != nil {
			return err
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if err = launchElevated(info); err != nil {
			if errors.Is(err, windows.ERROR_CANCELLED) {
				return errors.New("已取消管理员授权，未开启 TUN")
			}
			return errors.New("无法启动临时 TUN 程序，请确认 Windows 允许管理员授权")
		}
		child = info.process
		return nil
	})
	if err != nil {
		return nil, err
	}
	defer func() {
		if child != 0 {
			windows.CloseHandle(child)
		}
	}()
	pid, err := windows.GetProcessId(child)
	if err != nil || ctx.Err() != nil {
		return nil, errSession
	}
	handshake, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	stop := context.AfterFunc(handshake, func() { listener.Close() })
	defer stop()
	c, err := listener.Accept()
	if err != nil {
		return nil, errSession
	}
	if !sessionPeer(c, pid, true) || handshake.Err() != nil {
		c.Close()
		return nil, errSession
	}
	s := &sessionConn{Conn: c, child: child}
	child = 0
	return s, nil
}

// ShellExecuteEx may outlast the HTTP request. A late consent must not
// activate a device, nor allow simultaneous prompts.
func Authorize(ctx context.Context) (net.Conn, error) {
	if !promptPending.CompareAndSwap(false, true) {
		return nil, errors.New("正在等待 Windows 管理员授权，请勿重复开启 TUN")
	}
	type result struct {
		c   net.Conn
		err error
	}
	done := make(chan result)
	go func() {
		defer promptPending.Store(false)
		c, err := requestSession(ctx)
		select {
		case done <- result{c, err}:
		case <-ctx.Done():
			if c != nil {
				c.Close()
			}
		}
	}()
	select {
	case r := <-done:
		return r.c, r.err
	case <-ctx.Done():
		return nil, errors.New("等待管理员授权已取消或超时，未开启 TUN")
	}
}

func OpenPortable(conn net.Conn, opts tun.Options) (*Device, error) {
	b, err := encodeRequest(opts)
	if err != nil {
		conn.Close()
		return nil, err
	}
	return openDevice(conn, b, opts.MTU)
}

// RunPortable is called only by the tiny, single-purpose executable. The
// anonymous pipe client cannot be impersonated by its unprivileged server.
func RunPortable(args []string) error {
	if len(args) != 3 || args[0] != "--session" || !validSessionID(args[2]) || !windows.GetCurrentProcessToken().IsElevated() {
		return errSession
	}
	n, err := strconv.ParseUint(args[1], 10, 32)
	if err != nil || n == 0 {
		return errSession
	}
	pid := uint32(n)
	parent, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION|windows.SYNCHRONIZE, false, pid)
	if err != nil {
		return errSession
	}
	defer windows.CloseHandle(parent)
	path := make([]uint16, 32768)
	size := uint32(len(path))
	if windows.QueryFullProcessImageName(parent, 0, &path[0], &size) != nil {
		return errSession
	}
	self, err := os.Executable()
	if err != nil || !sameBundle(self, windows.UTF16ToString(path[:size])) {
		return errSession
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	c, err := winio.DialPipeAccess(ctx, portablePipe+args[2], windows.FILE_GENERIC_READ|windows.FILE_GENERIC_WRITE&^windows.FILE_APPEND_DATA)
	if err != nil {
		return errSession
	}
	defer c.Close()
	if !sessionPeer(c, pid, false) {
		return errSession
	}
	if w, err := windows.WaitForSingleObject(parent, 0); err != nil || w != uint32(windows.WAIT_TIMEOUT) {
		return errSession
	}
	tun.TunnelType = "Meta"
	handleDevice(c, func(opts tun.Options) (tun.Tun, error) { return tun.New(opts) })
	return nil
}

func sameBundle(helper, core string) bool {
	if !strings.EqualFold(filepath.Base(helper), portableBinary) || !strings.EqualFold(filepath.Base(core), clientBinary) {
		return false
	}
	a, err := os.Stat(filepath.Dir(helper))
	b, other := os.Stat(filepath.Dir(core))
	return err == nil && other == nil && os.SameFile(a, b)
}
