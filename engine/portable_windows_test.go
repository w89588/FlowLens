package engine

import (
	"context"
	"errors"
	"net"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestPortableTunConsent(t *testing.T) {
	e, _, _ := fakeWindowsEngine(t)
	e.listener = &mockMixedListener{address: "127.0.0.1:17891"}
	e.platform.system = true
	deny := errors.New("cancelled")
	ask := func(context.Context) (net.Conn, error) { return nil, deny }
	e.mu.Lock()
	if err := e.promptTun(t.Context(), ask); !errors.Is(err, deny) || !e.platform.system || e.platform.prompt != nil || e.tunActive() {
		t.Fatal("cancel changed proxy", err)
	}
	e.tunPrefs.Strict = true
	if err := e.promptTun(t.Context(), ask); err == nil || !strings.Contains(err.Error(), "严格路由") {
		t.Fatal(err)
	}
	e.tunPrefs.Strict = false
	e.mu.Unlock()
	for _, path := range []string{"/flowlens/tun", "/flowlens/data-directory"} {
		w := httptest.NewRecorder()
		e.dispatch(w, httptest.NewRequest("POST", path, strings.NewReader(`{"enabled":true}`)), true)
		if w.Code != 403 {
			t.Fatal("paired caller not rejected", path)
		}
	}
}

func TestPortableStopDuringPrompt(t *testing.T) {
	e, _, _ := fakeWindowsEngine(t)
	e.listener = &mockMixedListener{address: "127.0.0.1:17891"}
	started := make(chan struct{})
	result := make(chan error, 1)
	core, helper := net.Pipe()
	defer helper.Close()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	go func() {
		e.mu.Lock()
		defer e.mu.Unlock()
		result <- e.promptTun(ctx, func(w context.Context) (net.Conn, error) {
			close(started)
			<-w.Done()
			return core, nil
		})
	}()
	<-started
	e.mu.Lock()
	if e.promptTun(ctx, nil) == nil {
		t.Fatal("duplicate UAC")
	}
	if err := e.setTun(false); err != nil {
		t.Fatal(err)
	}
	e.mu.Unlock()
	select {
	case err := <-result:
		if err == nil {
			t.Fatal("late consent accepted")
		}
	case <-ctx.Done():
		t.Fatal("stop did not cancel")
	}
	helper.SetReadDeadline(time.Now().Add(time.Second))
	if n, err := helper.Read(make([]byte, 4)); n != 0 || err == nil {
		t.Fatal("late helper was used")
	}
}
