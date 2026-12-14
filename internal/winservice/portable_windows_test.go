package winservice

import (
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	tun "github.com/metacubex/sing-tun"
	winio "github.com/tailscale/go-winio"
	"golang.org/x/sys/windows"
)

func TestPortablePinAndUAC(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "安装 目录")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, portableBinary)
	body := []byte("fixture")
	if err := os.WriteFile(path, body, 0600); err != nil {
		t.Fatal(err)
	}
	digest := fmt.Sprintf("%x", sha256.Sum256(body))
	count := 0
	launch := func(file string) error {
		count++
		if file != path {
			t.Fatal("wrong program")
		}
		if f, err := os.OpenFile(path, os.O_WRONLY, 0); err == nil {
			f.Close()
			t.Fatal("helper was replaceable")
		}
		info, err := portableInfo(path, strings.Repeat("ab", 32))
		if err != nil || windows.UTF16PtrToString(info.verb) != "runas" || windows.UTF16PtrToString(info.file) != path || !strings.HasPrefix(windows.UTF16PtrToString(info.parameters), "--session ") || windows.UTF16PtrToString(info.directory) == dir {
			t.Fatal("bad UAC arguments", err)
		}
		return nil
	}
	if err := withPinnedHelper(dir, digest, launch); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"", strings.Repeat("x", 64), strings.Repeat("a", 64) + " --run"} {
		if _, err := portableInfo(path, id); err == nil {
			t.Fatal("accepted arbitrary arguments")
		}
	}
	if err := os.WriteFile(path, []byte("replaced"), 0600); err != nil {
		t.Fatal(err)
	}
	if withPinnedHelper(dir, digest, launch) == nil || withPinnedHelper(dir, "", launch) == nil || count != 1 {
		t.Fatal("accepted changed or unpinned helper")
	}
	if RunPortable([]string{"install"}) == nil {
		t.Fatal("management accepted")
	}
	if !sameBundle(path, filepath.Join(dir, clientBinary)) || sameBundle(path, filepath.Join(t.TempDir(), clientBinary)) {
		t.Fatal("invalid sibling check")
	}
}

// Exercise kernel PID checks and packet exchange on a real Windows pipe.
// Replace only the Wintun device, without touching the host's routes.
func TestPortableWindowsPipe(t *testing.T) {
	id := fmt.Sprintf("%064x", time.Now().UnixNano())
	l, err := listenSession(id)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	stop := context.AfterFunc(ctx, func() { l.Close() })
	defer stop()
	end := make(chan error, 1)
	adapter, stack := net.Pipe()
	defer stack.Close()
	stack.SetDeadline(time.Now().Add(5 * time.Second))
	pid := uint32(os.Getpid())
	go func() {
		c, err := winio.DialPipeAccess(ctx, portablePipe+id, windows.FILE_GENERIC_READ|windows.FILE_GENERIC_WRITE&^windows.FILE_APPEND_DATA)
		if err != nil {
			end <- err
			l.Close()
			return
		}
		if !sessionPeer(c, pid, false) || sessionPeer(c, pid+1, false) {
			c.Close()
			end <- errSession
			return
		}
		handleDevice(c, func(tun.Options) (tun.Tun, error) { return adapter, nil })
		end <- nil
	}()
	c, err := l.Accept()
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	if !sessionPeer(c, pid, true) || sessionPeer(c, pid+1, true) {
		t.Fatal("PID verification")
	}
	d, err := OpenPortable(c, tun.Options{Name: "FlowLens", AutoRoute: true, MTU: 1500})
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	raw := make([]byte, 20)
	raw[0], raw[3] = 0x45, 20
	if _, err = d.Write(raw); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, 64)
	if n, err := stack.Read(got); err != nil || !bytes.Equal(got[:n], raw) {
		t.Fatal("packet", err)
	}
	d.Close()
	select {
	case err := <-end:
		if err != nil {
			t.Fatal(err)
		}
	case <-ctx.Done():
		t.Fatal("adapter still open")
	}
	if _, err = stack.Read(got); err == nil {
		t.Fatal("adapter survived")
	}
}
