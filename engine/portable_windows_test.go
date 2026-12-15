package engine

import (
	"context"
	"errors"
	"io"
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

func TestRememberedPortableTun(t *testing.T) {
	for _, action := range []string{"cancel", "stop", "proxyChanged", "tunOnly", "systemOnly", "forgotten"} {
		t.Run(action, func(t *testing.T) {
			e, store, prior := fakeWindowsEngine(t)
			p := residentPrefs{Remember: action != "forgotten", Running: true, Entry: "both", Port: 17891, Fingerprint: prior.fingerprint()}
			if action == "tunOnly" {
				p.Entry = "tun"
			}
			if action == "systemOnly" {
				p.Entry = "system"
			}
			e.resident.prefs = p
			ask := make(chan context.Context, 1)
			release := make(chan struct{})
			core, helper := net.Pipe()
			defer helper.Close()
			defer core.Close()
			authorize := func(ctx context.Context) (net.Conn, error) {
				ask <- ctx
				<-release
				if action == "cancel" || action == "tunOnly" {
					return nil, errors.New("已取消管理员授权")
				}
				return core, nil
			}
			e.mu.Lock()
			err := e.resumeWithAuthorization(authorize)
			pending := e.platform.prompt != nil
			system := e.platform.system
			e.mu.Unlock()
			if err != nil || system != (action != "tunOnly" && action != "forgotten") {
				t.Fatal("unexpected synchronous result", err, system)
			}
			if action == "systemOnly" || action == "forgotten" {
				close(release)
				if pending {
					t.Fatal("prompt without remembered TUN")
				}
				return
			}
			if !pending {
				t.Fatal("missing startup prompt")
			}
			var wait context.Context
			select {
			case wait = <-ask:
			case <-time.After(3 * time.Second):
				t.Fatal("no authorization request")
			}
			e.mu.Lock()
			if e.resumeWithAuthorization(authorize) == nil {
				t.Error("duplicate prompt")
			}
			if action == "stop" {
				_ = e.setTun(false)
				_ = e.trackResident("/flowlens/tun", nil)
			}
			if action == "proxyChanged" {
				other := "other.invalid:8181"
				store.state.Values["ProxyServer"] = &other
			}
			e.mu.Unlock()
			close(release)
			if action == "stop" || action == "proxyChanged" {
				helper.SetReadDeadline(time.Now().Add(3 * time.Second))
				if _, err := helper.Read(make([]byte, 1)); !errors.Is(err, io.EOF) {
					t.Fatal("late session not closed", err)
				}
			}
			select {
			case <-wait.Done():
			case <-time.After(3 * time.Second):
				t.Fatal("prompt did not finish")
			}
			e.mu.Lock()
			defer e.mu.Unlock()
			if e.platform.prompt != nil || e.tunActive() || e.platform.system != system {
				t.Fatal("unexpected network change")
			}
			if action == "stop" {
				if e.resident.retry || e.resident.message != "" || e.resident.prefs.Entry != "system" {
					t.Fatal("late prompt overrode stop")
				}
			} else if !e.resident.retry || e.resident.message == "" || e.resident.prefs != p || e.health.link.timer.armed() {
				t.Fatal("expected manual retry only", e.resident)
			}
		})
	}
}
