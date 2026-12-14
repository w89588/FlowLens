package engine

import (
	"errors"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/listener/mixed"
	"github.com/metacubex/mihomo/listener/sing_tun"
	"github.com/mintfog/sniffy/flowlens/internal/winservice"
)

func TestTunServiceLocalConsent(t *testing.T) {
	e := &Engine{}
	for _, m := range []string{"GET", "POST"} {
		w := httptest.NewRecorder()
		e.dispatch(w, httptest.NewRequest(m, "/flowlens/tun-service", nil), true)
		if w.Code != 403 {
			t.Fatal("paired request allowed", m, w.Code)
		}
	}
	status := winservice.Status{Manageable: true}
	inspect := func() winservice.Status { return status }
	var calls []string
	api := func(method, body string) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		e.handleTunService(w, httptest.NewRequest(method, "/flowlens/tun-service", strings.NewReader(body)), inspect, func(a string) error {
			calls = append(calls, a)
			return nil
		})
		return w
	}
	if w := api("GET", ""); w.Code != 200 || !strings.Contains(w.Body.String(), `"manageable":true`) {
		t.Fatal(w)
	}
	if w := api("DELETE", ""); w.Code != 405 {
		t.Fatal(w)
	}
	const install = `{"action":"install","confirm":true}`
	const repair = `{"action":"repair","confirm":true}`
	const remove = `{"action":"uninstall","confirm":true}`
	for _, body := range []string{"", `{"action":"install"}`, `{"action":"stop","confirm":true}`, `{"action":"install","confirm":true,"path":"D:"}`,
		install + "{}", install + strings.Repeat(" ", 1024), repair, remove} {
		if w := api("POST", body); w.Code != 400 {
			t.Fatal(w)
		}
	}
	status = winservice.Status{Message: "不可管理"}
	if w := api("POST", install); w.Code != 400 {
		t.Fatal(w)
	}
	status.Manageable = true
	e.platform.tun = &sing_tun.Listener{}
	if w := api("POST", install); w.Code != 400 || len(calls) != 0 {
		t.Fatal(w, calls)
	}
	e.platform.tun = nil
	if w := api("POST", install); w.Code != 200 {
		t.Fatal(w)
	}
	status.Installed = true
	if w := api("POST", install); w.Code != 400 {
		t.Fatal(w)
	}
	for _, body := range []string{repair, remove} {
		if w := api("POST", body); w.Code != 200 {
			t.Fatal(w)
		}
	}
	if strings.Join(calls, ",") != "install,repair,uninstall" {
		t.Fatal(calls)
	}
}

func TestTunServiceActionLeavesSystemProxyAlone(t *testing.T) {
	e := &Engine{listener: &mixed.Listener{}}
	e.platform.system = true
	inspect := func() winservice.Status { return winservice.Status{Manageable: true} }
	cancelled := errors.New("cancelled")
	err := e.manageTunService("install", inspect, func(action string) error {
		if !e.mu.TryLock() {
			t.Fatal("engine held while waiting for UAC")
		}
		err := e.switchEntry("tun")
		e.mu.Unlock()
		if err == nil || !strings.Contains(err.Error(), "正在管理") || !e.platform.system {
			t.Fatalf("TUN entry not guarded: %v", err)
		}
		if e.manageTunService("install", inspect, nil) == nil {
			t.Fatal("parallel service change")
		}
		return cancelled
	})
	if !errors.Is(err, cancelled) || e.managingService || !e.platform.system {
		t.Fatalf("bad state after cancellation %v", err)
	}
}

func TestTunServiceTimeoutRetainsReservation(t *testing.T) {
	e := &Engine{listener: &mixed.Listener{}}
	e.platform.system = true
	started, release := make(chan struct{}), make(chan struct{})
	defer func() {
		select {
		case <-release:
		default:
			close(release)
		}
	}()
	timer := make(chan time.Time, 1)
	finished := make(chan error, 1)
	inspect := func() winservice.Status { return winservice.Status{Installed: true, Manageable: true} }
	go func() {
		finished <- e.manageTunServiceUntil("repair", inspect, func(string) error { close(started); <-release; return nil }, timer)
	}()
	<-started
	timer <- time.Now()
	if err := <-finished; err == nil || !strings.Contains(err.Error(), "超时") {
		t.Fatal("missing timeout", err)
	}
	if e.manageTunService("uninstall", inspect, nil) == nil {
		t.Fatal("second operation accepted")
	}
	e.mu.Lock()
	err := e.switchEntry("tun")
	stillBusy := e.managingService && e.platform.system
	e.mu.Unlock()
	if err == nil || !strings.Contains(err.Error(), "正在管理") || !stillBusy {
		t.Fatal("TUN resumed before helper exit", err)
	}
	close(release)
	until := time.Now().Add(time.Second)
	for time.Now().Before(until) {
		e.mu.Lock()
		busy := e.managingService
		e.mu.Unlock()
		if !busy {
			return
		}
		time.Sleep(time.Millisecond)
	}
	t.Fatal("busy stuck after real completion")
}

func TestTunServiceTimeoutWhileVerifyingSkipsPrompt(t *testing.T) {
	e := &Engine{}
	timer := make(chan time.Time, 1)
	entered := make(chan struct{})
	allowCheck := make(chan struct{})
	called := make(chan struct{}, 1)
	result := make(chan error, 1)
	go func() {
		result <- e.manageTunServiceUntil("install", func() winservice.Status {
			close(entered)
			<-allowCheck
			return winservice.Status{Manageable: true}
		}, func(string) error { called <- struct{}{}; return nil }, timer)
	}()
	<-entered
	timer <- time.Now()
	err := <-result
	close(allowCheck)
	if err == nil {
		t.Fatal("missing precheck timeout")
	}
	until := time.Now().Add(time.Second)
	for time.Now().Before(until) {
		e.mu.Lock()
		busy := e.managingService
		e.mu.Unlock()
		if !busy {
			if len(called) > 0 {
				t.Fatal("late UAC request after caller timeout")
			}
			return
		}
		time.Sleep(time.Millisecond)
	}
	t.Fatal("busy after cancelled precheck")
}
