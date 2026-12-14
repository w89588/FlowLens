package engine

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"time"

	"github.com/mintfog/sniffy/flowlens/internal/winservice"
)

func (e *Engine) tunServiceAPI(w http.ResponseWriter, r *http.Request) {
	e.handleTunService(w, r, winservice.Inspect, winservice.Request)
}

func (e *Engine) handleTunService(w http.ResponseWriter, r *http.Request, inspect func() winservice.Status, request func(string) error) {
	switch r.Method {
	case http.MethodGet:
		s := inspect()
		e.mu.Lock()
		active, busy := e.tunActive(), e.managingService || e.platform.prompt != nil
		e.mu.Unlock()
		send(w, map[string]any{"service": s, "tun": active, "busy": busy}, nil)
	case http.MethodPost:
		var in struct {
			Action  string `json:"action"`
			Confirm bool   `json:"confirm"`
		}
		decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024))
		decoder.DisallowUnknownFields()
		if decoder.Decode(&in) != nil || decoder.Decode(new(any)) != io.EOF || !in.Confirm ||
			(in.Action != "install" && in.Action != "repair" && in.Action != "uninstall") {
			send(w, nil, errors.New("请确认有效的 TUN 服务操作"))
			return
		}
		err := e.manageTunService(in.Action, inspect, request)
		e.logAction("/flowlens/tun-service", err)
		send(w, nil, err)
	default:
		http.Error(w, "GET or POST required", http.StatusMethodNotAllowed)
	}
}

func (e *Engine) manageTunService(action string, inspect func() winservice.Status, request func(string) error) error {
	timer := time.NewTimer(100 * time.Second)
	defer timer.Stop()
	return e.manageTunServiceUntil(action, inspect, request, timer.C)
}

func (e *Engine) manageTunServiceUntil(action string, inspect func() winservice.Status, request func(string) error, timeout <-chan time.Time) error {
	// Reserve the TUN entry before checking the service. Keep the other
	// controls and proxy available while the user responds to Windows UAC.
	e.mu.Lock()
	if e.managingService || e.platform.prompt != nil || e.tunActive() {
		e.mu.Unlock()
		return errors.New("请先关闭 TUN，并等待其他服务操作完成")
	}
	e.managingService = true
	e.mu.Unlock()
	cancelled := make(chan struct{})
	defer close(cancelled)
	done := make(chan error, 1)
	go func() {
		var err error
		defer func() {
			e.mu.Lock()
			e.managingService = false
			e.mu.Unlock()
			done <- err
		}()
		s := inspect()
		if !s.Manageable {
			err = errors.New(s.Message)
			return
		}
		if s.Installed == (action == "install") {
			err = errors.New("服务状态已改变，请刷新后重试")
			return
		}
		// Slow verification may outlive the UI request. Do not open a new
		// authorization prompt after the request has already timed out.
		select {
		case <-cancelled:
			return
		default:
		}
		if e.lifecycle != nil && e.lifecycle.Err() != nil {
			err = errors.New("应用正在退出，已取消本次服务操作")
			return
		}
		err = request(action)
	}()
	select {
	case err := <-done:
		return err
	case <-timeout:
		return errors.New("等待管理员授权或服务操作超时。操作仍在进行，完成前无法切换 TUN，请稍后刷新")
	}
}
