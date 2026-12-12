package engine

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"
)

const refreshInterval = 6 * time.Hour

var retryDelays = [...]time.Duration{time.Minute, 5 * time.Minute, 15 * time.Minute}

// Store status codes, never upstream response bodies, endpoint URLs or errors.
// Failures belong to a library entry, not its rollback history.
type subscriptionSchedule struct {
	Next     int64 `json:"next,omitempty"`
	Failures int   `json:"failures,omitempty"`
	Code     int   `json:"code,omitempty"`
	Retry    bool  `json:"retry,omitempty"`
}

type subscriptionError struct {
	code  int
	after time.Duration
}

func (f subscriptionError) Error() string {
	if f.code == 0 {
		return "订阅下载失败，请检查网络和证书"
	}
	return fmt.Sprintf("订阅返回 HTTP %d", f.code)
}

func retryAfter(raw string, now time.Time) time.Duration {
	v := strings.TrimSpace(raw)
	if seconds, err := strconv.ParseUint(v, 10, 32); err == nil {
		return time.Duration(seconds) * time.Second
	}
	if when, err := http.ParseTime(v); err == nil && when.After(now) {
		return when.Sub(now)
	}
	return 0
}

func (s *subscriptionSchedule) fail(err error, now time.Time) {
	delay := refreshInterval
	var failure subscriptionError
	s.Code = -1 // invalid content, conflict, validation or persistence error
	if !s.Retry {
		s.Failures = 0
	}
	s.Retry = false
	s.Failures = min(max(0, s.Failures), len(retryDelays)) + 1
	if errors.As(err, &failure) || errors.Is(err, context.DeadlineExceeded) {
		code := failure.code
		s.Code = code
		temporary := code == 0 || code == 408 || code == 425 || code == 429 || code >= 500 && code < 600
		if temporary && s.Failures <= len(retryDelays) {
			delay = retryDelays[s.Failures-1]
			s.Retry = true
		}
		delay = max(delay, failure.after)
	}
	s.Next = now.Add(delay).UnixMilli()
}

func (s subscriptionSchedule) problem() string {
	if s.Failures == 0 {
		return ""
	}
	if s.Code < 0 {
		return "更新未通过校验或无法保存，请手动更新查看原因"
	}
	return subscriptionError{code: s.Code}.Error()
}

func (x libraryEntry) nextRefresh(p Profile, now time.Time) int64 {
	if !p.Auto || p.URL == "" {
		return 0
	}
	if x.Schedule.Next > 0 {
		return x.Schedule.Next
	}
	base := p.FetchedAt
	if base <= 0 {
		base = x.Updated
	}
	if base <= 0 || base > now.Add(refreshInterval).UnixMilli() {
		return now.UnixMilli()
	}
	return time.UnixMilli(base).Add(refreshInterval).UnixMilli()
}

func subscriptionNotice(p Profile, now time.Time) string {
	u := p.Usage
	if u == nil || p.URL == "" {
		return ""
	}
	var parts []string
	if u.Expire != nil && *u.Expire > 0 {
		remaining := *u.Expire - now.Unix()
		if remaining <= 0 {
			parts = append(parts, "订阅已到期")
		} else if remaining <= 7*86400 {
			parts = append(parts, fmt.Sprintf("订阅将在 %d 天内到期", (remaining+86399)/86400))
		}
	}
	if u.Total != nil && *u.Total > 0 && u.Upload != nil && u.Download != nil && *u.Upload >= 0 && *u.Download >= 0 {
		left := *u.Total - *u.Upload
		if left <= *u.Download {
			parts = append(parts, "订阅流量已用完")
		} else if left-*u.Download <= *u.Total/10 {
			parts = append(parts, "订阅流量剩余不超过 10%")
		}
	}
	return strings.Join(parts, "，")
}

// Only returned to the local UI. Never include subscription names or URLs in
// the paired device endpoint, desktop logs or system notifications.
func (e *Engine) subscriptionStatus(now time.Time) map[string]any {
	var current string
	other := 0
	for _, x := range e.library.Entries {
		p := x.profile(e.profile)
		msg := subscriptionNotice(p, now)
		if p.Auto && p.URL != "" && x.Schedule.Failures > 0 {
			if msg != "" {
				msg += "，"
			}
			msg += "自动更新失败"
			if x.Schedule.Retry {
				msg += "，等待重试"
			}
		}
		if x.ID == e.library.Active {
			current = msg
		} else if msg != "" {
			other++
		}
	}
	if current == "" && other == 0 {
		return nil
	}
	return map[string]any{"message": current, "others": other}
}

func (e *Engine) refreshLibrary(ctx context.Context, fetch fetchProfile, now time.Time) {
	e.mu.Lock()
	if e.trial != nil {
		e.mu.Unlock()
		return
	}
	var ids []string
	for _, x := range e.library.Entries {
		if due := x.nextRefresh(x.profile(e.profile), now); due > 0 && due <= now.UnixMilli() {
			ids = append(ids, x.ID)
		}
	}
	e.mu.Unlock()
	for _, id := range ids {
		if ctx.Err() != nil {
			return
		}
		e.mu.Lock()
		x := e.library.find(id)
		if x == nil {
			e.mu.Unlock()
			continue
		}
		due := x.nextRefresh(x.profile(e.profile), now)
		req := libraryRequest{Action: "refresh", ID: id, Revision: e.library.Revision}
		e.mu.Unlock()
		if due == 0 || due > now.UnixMilli() {
			continue
		}
		started := time.Now()
		_, err := e.libraryCommand(ctx, req, fetch)
		if err == nil || errors.Is(err, staleLibrary) || ctx.Err() != nil {
			continue
		}
		e.mu.Lock()
		if e.trial == nil && e.library.Revision == req.Revision {
			l := e.copyLibrary()
			entry := l.find(id)
			entry.Schedule.fail(err, now.Add(time.Since(started)))
			if e.saveLibrary(e.profile, l) != nil {
				// Back off in memory on disk failure, too.
				e.library.find(id).Schedule = entry.Schedule
			}
		}
		e.mu.Unlock()
	}
}

func (e *Engine) autoUpdate(ctx context.Context) {
	tick := time.NewTicker(30 * time.Second)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
			e.refreshLibrary(ctx, e.fetchSubscription, time.Now())
		}
	}
}
