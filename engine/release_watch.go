package engine

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"time"
)

const (
	releasePrefs    = "release-check.json"
	releaseInterval = 12 * time.Hour
	releaseRetry    = 30 * time.Minute
)

// Only an application host starts the watcher. Creating a library engine or
// opening a paired capture view must not itself make a public request.
func (e *Engine) StartReleaseChecks() {
	s := &e.appUpdates
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.started || e.lifecycle == nil {
		return
	}
	s.started = true
	s.status = currentAppStatus()
	if s.status.Target == "unsupported" {
		return
	}
	var pref struct{ Enabled bool }
	b, err := os.ReadFile(filepath.Join(e.home, releasePrefs))
	switch {
	case os.IsNotExist(err):
		s.status.Auto = true
	case err == nil && json.Unmarshal(b, &pref) == nil:
		s.status.Auto = pref.Enabled
	default:
		s.status.Message = "无法读取检查更新偏好，已暂停自动检查。"
	}
	s.wake = make(chan struct{}, 1)
	go func() {
		timer := time.NewTimer(20 * time.Second)
		defer timer.Stop()
		for {
			select {
			case <-e.lifecycle.Done():
				return
			case <-timer.C:
			case <-s.wake:
			}
			if e.lifecycle.Err() != nil {
				return
			}
			e.scheduledReleaseCheck(e.lifecycle, time.Now(), e.readUpdate)
			timer.Reset(time.Minute)
		}
	}()
}

// Call with state.mu held. Downloading, installing, opening a browser and gh
// authentication remain explicit UI actions regardless of this preference.
func (e *Engine) setReleaseAuto(enabled bool) (appUpdateStatus, error) {
	s := &e.appUpdates
	if s.status.Target == "unsupported" {
		return s.status, errors.New("当前平台不支持自动检查")
	}
	b, _ := json.Marshal(map[string]bool{"enabled": enabled})
	path := filepath.Join(e.home, releasePrefs)
	if os.WriteFile(path+".new", b, 0600) != nil || os.Rename(path+".new", path) != nil {
		return s.status, errors.New("无法保存检查更新偏好")
	}
	s.status.Auto = enabled
	if enabled {
		s.status.NextCheck = 0
		select {
		case s.wake <- struct{}{}:
		default:
		}
	}
	return s.status, nil
}

func (e *Engine) scheduledReleaseCheck(ctx context.Context, now time.Time, read appReleaseReader) {
	s := &e.appUpdates
	s.mu.Lock()
	defer s.mu.Unlock()
	old := s.status
	if !old.Auto || old.Target == "unsupported" || old.busy() || old.Stage == "ready" || ctx.Err() != nil {
		return
	}
	if due := time.UnixMilli(old.NextCheck); now.Before(due) && due.Sub(now) <= releaseInterval {
		return
	}
	e.checkReleaseLocked(ctx, false, true, now, read)
}

// Called and returned with state.mu locked. Release it throughout network IO
// so polling and the rest of the core stay responsive.
func (e *Engine) checkReleaseLocked(ctx context.Context, viaGH, automatic bool, now time.Time, read appReleaseReader) appUpdateStatus {
	state := &e.appUpdates
	old := state.status
	s := currentAppStatus()
	s.Target, s.Portable, s.Auto, s.LastCheck = old.Target, old.Portable, old.Auto, old.LastCheck
	s.ViaGH, s.Stage = viaGH, "checking"
	state.status = s
	state.mu.Unlock()
	lookup, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	var buf bytes.Buffer
	err := read(lookup, viaGH, 0, &updateWriter{out: &buf, limit: 2 << 20})
	if err == nil {
		s, err = parseAppRelease(buf.Bytes(), s)
	}
	// After a restart, reuse the private APK only if the current GitHub
	// release still offers it and its contents pass verification again.
	if err == nil && s.Target == "android-arm64" && s.Stage == "available" {
		if dir, dirErr := appUpdateDir(e.home); dirErr == nil {
			if signed, verifyErr := verifyUpdateFile(filepath.Join(dir, s.Name), s); verifyErr == nil {
				s.Stage, s.Signed, s.Received = "ready", signed, s.Size
			}
		}
	}
	state.mu.Lock()
	// An unchanged offer must keep the locally verified package and its
	// platform signature result. Never reuse a package for a changed digest,
	// missing asset or withdrawn release. Install still verifies the file.
	if err == nil && s.Target != "android-arm64" && old.Stage == "ready" && s.Stage == "available" &&
		s.Version == old.Version && s.SHA256 == old.SHA256 && s.Name == old.Name && s.Size == old.Size {
		s.Stage, s.Signed, s.Received = "ready", old.Signed, old.Received
	}
	s.NextCheck = now.Add(releaseInterval).UnixMilli()
	if err != nil {
		if s.Version != "" {
			// The version was verified, but the package was absent or invalid.
			// Never enable downloading an asset without a matching digest.
			s.Stage = "published"
		} else if old.Stage == "ready" || automatic && (old.Stage == "available" || old.Stage == "published") {
			s = old
		} else {
			s.Stage = "idle"
		}
		s.NextCheck = now.Add(releaseRetry).UnixMilli()
		s.Message = err.Error()
	}
	s.LastCheck = now.UnixMilli()
	state.status = s
	return s
}

func (e *Engine) updateNotice() string {
	s := &e.appUpdates
	s.mu.Lock()
	defer s.mu.Unlock()
	switch s.status.Stage {
	case "available", "published", "ready":
		return s.status.Version
	}
	return ""
}
