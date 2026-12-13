//go:build !android

package ohvpn

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

type tunnel struct {
	mu   sync.Mutex
	file *os.File
}

func (t *tunnel) Attach(fd int) error {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.file = os.NewFile(uintptr(fd), "test tunnel")
	return nil
}
func (t *tunnel) Detach() {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.file.Close()
	t.file = nil
}
func (t *tunnel) VPNActive() bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.file != nil
}

func waitFor(t *testing.T, h *Host, want string) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if strings.HasPrefix(h.State(), want) {
			return
		}
		time.Sleep(time.Millisecond)
	}
	t.Fatalf("wanted %q, got %q", want, h.State())
}

func begin(t *testing.T, h *Host, tun *tunnel) Start {
	t.Helper()
	dir := t.TempDir()
	msg, err := h.Begin(dir, tun, `{"mtu":1500,"routes":["::/0"]}`)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(h.Stop)
	var q Start
	if json.Unmarshal([]byte(msg), &q) != nil || len(q.Nonce) != 64 || h.State() != "pending" {
		t.Fatal("invalid session")
	}
	if st, err := os.Stat(q.Path); err != nil || st.Mode().Perm() != 0600 {
		t.Fatal("unprotected channel")
	}
	if _, err = h.Begin(dir, tun, "{}"); err == nil {
		t.Fatal("two simultaneous sessions")
	}
	return q
}

func openSession(t *testing.T, ext *Extension, q Start) {
	t.Helper()
	b, err := ext.Open(filepath.Dir(q.Path))
	var received Start
	if err != nil || json.Unmarshal([]byte(b), &received) != nil || received.Path != q.Path || received.Nonce != q.Nonce || string(received.Settings) != string(q.Settings) {
		t.Fatal("session negotiation failed", err)
	}
}

func TestTransferAndOwnership(t *testing.T) {
	var h Host
	var ext Extension
	var tun tunnel
	q := begin(t, &h, &tun)
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatal(err)
	}
	defer w.Close()
	fd, err := unix.Dup(int(r.Fd()))
	r.Close()
	if err != nil {
		t.Fatal(err)
	}
	openSession(t, &ext, q)
	if err = ext.Join(q.Nonce, fd); err != nil {
		t.Fatal(err)
	}
	defer ext.Close()
	waitFor(t, &h, "active")
	if _, err = w.Write([]byte("a")); err != nil {
		t.Fatal(err)
	}
	var b [1]byte
	if n, err := tun.file.Read(b[:]); err != nil || n != 1 || b[0] != 'a' {
		t.Fatal("lost descriptor", err)
	}
	if h.Resolve("bad", "192.0.2.3:80", 6) != "" || h.Resolve("192.0.2.1:42", "192.0.2.2:42", 1) != "" {
		t.Fatal("invalid request")
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		reply := ""
		for {
			msg := ext.Next(reply)
			if msg == "" {
				return
			}
			var q Query
			if json.Unmarshal([]byte(msg), &q) != nil || q.Dst != "2001:db8::1" || q.Dport != 443 {
				return
			}
			name := fmt.Sprintf("net.example.app%d", q.Sport)
			if q.Sport == 1 {
				name = "../bad"
			}
			if q.Sport == 2 {
				name = "UID 10234"
			}
			resp, _ := json.Marshal(Reply{q.ID, name})
			reply = string(resp)
		}
	}()
	var group sync.WaitGroup
	for i := 1; i <= 12; i++ {
		group.Add(1)
		go func() {
			defer group.Done()
			want := fmt.Sprintf("net.example.app%d", i)
			if i == 1 {
				want = ""
			}
			if i == 2 {
				want = "UID 10234"
			}
			if got := h.Resolve(fmt.Sprintf("[2001:db8::2]:%d", i), "[2001:db8::1]:443", int32(6+i%2*11)); got != want {
				t.Errorf("wrong owner %q for %d", got, i)
			}
		}()
	}
	group.Wait()
	ext.Close()
	waitFor(t, &h, "off")
	if tun.VPNActive() {
		t.Fatal("extension death retained TUN")
	}
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("extension reader not released")
	}
}

func TestCancelAndReject(t *testing.T) {
	var h Host
	var ext Extension
	var tun tunnel
	first := begin(t, &h, &tun)
	h.Stop()
	h.Stop()
	if _, err := os.Stat(first.Path); !os.IsNotExist(err) {
		t.Fatal("leaked socket")
	}
	next := begin(t, &h, &tun)
	f, err := os.Open(os.DevNull)
	if err != nil {
		t.Fatal(err)
	}
	fd, err := unix.Dup(int(f.Fd()))
	f.Close()
	if err != nil {
		t.Fatal(err)
	}
	openSession(t, &ext, next)
	if err = ext.Join(first.Nonce, fd); err != nil {
		t.Fatal(err)
	}
	defer ext.Close()
	waitFor(t, &h, "VPN 连接失败")
	if tun.VPNActive() {
		t.Fatal("accepted previous session")
	}
	q := begin(t, &h, &tun)
	ext.Close()
	openSession(t, &ext, q)
	if err := ext.Fail(q.Nonce, "系统拒绝"); err != nil {
		t.Fatal(err)
	}
	waitFor(t, &h, "VPN 连接失败 系统拒绝")
	if tun.VPNActive() {
		t.Fatal("failed connection must not become active")
	}
}
