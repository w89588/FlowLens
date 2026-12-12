//go:build windows

package engine

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"testing"
	"time"
)

func TestAutomaticSchedule(t *testing.T) {
	now := time.Now().Truncate(time.Second)
	s := subscriptionSchedule{}
	for i, want := range []time.Duration{time.Minute, 5 * time.Minute, 15 * time.Minute, refreshInterval, time.Minute} {
		s.fail(subscriptionError{code: 503}, now)
		if s.Next != now.Add(want).UnixMilli() || s.Retry != (i != 3) {
			t.Fatal(i, s)
		}
	}
	s = subscriptionSchedule{}
	s.fail(subscriptionError{code: 429, after: retryAfter("600", now)}, now)
	if s.Next != now.Add(10*time.Minute).UnixMilli() || retryAfter(now.Add(time.Hour).UTC().Format(http.TimeFormat), now) != time.Hour {
		t.Fatal("ignored retry-after")
	}
	for _, err := range []error{subscriptionError{code: 403}, errors.New("invalid content with password")} {
		s.fail(err, now)
		if s.Retry || s.Next != now.Add(refreshInterval).UnixMilli() || strings.Contains(s.problem(), "password") {
			t.Fatal("permanent error was retried or leaked")
		}
	}
	p := Profile{URL: "https://unit.invalid/hide", YAML: libYAML, Auto: true, FetchedAt: now.Add(-refreshInterval).UnixMilli()}
	e := &Engine{home: t.TempDir(), profile: p, library: newLibrary()}
	calls := 0
	fail := func(context.Context, string) (downloadedProfile, error) {
		calls++
		return downloadedProfile{}, subscriptionError{code: 502}
	}
	e.refreshLibrary(t.Context(), fail, now)
	e.refreshLibrary(t.Context(), fail, now.Add(30*time.Second))
	if calls != 1 || e.subscriptionStatus(now) == nil || !sameValue(e.profile, p) {
		t.Fatal("backoff or rollback failed")
	}
	restored := &Engine{home: e.home}
	var err error
	restored.profile, err = restored.loadRouting()
	if err != nil || !restored.library.Entries[0].Schedule.Retry {
		t.Fatal("lost backoff across restart", err)
	}
	restored.refreshLibrary(t.Context(), func(context.Context, string) (downloadedProfile, error) {
		calls++
		return downloadedProfile{YAML: libYAML}, nil
	}, now.Add(2*time.Minute))
	if calls != 2 || restored.subscriptionStatus(now) != nil || len(restored.library.Entries[0].History) > 0 {
		t.Fatal("recovery polluted history or retained stale warning")
	}
	restored.refreshLibrary(t.Context(), fail, now.Add(3*time.Minute))
	if calls != 2 {
		t.Fatal("success did not reset the clock")
	}
	testLibCall(t, restored, libraryRequest{ID: restored.library.Active, Action: "auto", Auto: false}, false, nil)
	restored.refreshLibrary(t.Context(), fail, now.Add(2*refreshInterval))
	if calls != 2 {
		t.Fatal("disabled subscription updated")
	}
}

func TestSubscriptionReminder(t *testing.T) {
	now := time.Unix(2000000000, 0)
	p := Profile{URL: "https://unit.invalid/private-key", YAML: DefaultProfile}
	for _, tc := range []struct{ header, expected string }{
		{"expire=2000604801", ""}, {"expire=2000604800", "7 天内到期"}, {"expire=1999999999", "已到期"},
		{"total=100; download=90", ""}, {"total=100; upload=5; download=85", "10%"},
		{"total=100; upload=99; download=9223372036854775807", "已用完"},
	} {
		p.Usage = parseUsage([]string{tc.header}, now)
		text := subscriptionNotice(p, now)
		if tc.expected == "" && text != "" || !strings.Contains(text, tc.expected) {
			t.Fatal(tc, text)
		}
	}
	e := &Engine{profile: Profile{YAML: DefaultProfile}, library: newLibrary()}
	e.library.Entries = append(e.library.Entries, libraryEntry{ID: "other", Name: "private-1", Saved: &p})
	notice := e.subscriptionStatus(now)
	b, _ := json.Marshal(notice)
	if notice["others"] != 1 || strings.Contains(string(b), "private") {
		t.Fatal("inactive reminder disclosure")
	}
}

func TestCancelledOrStaleAutoUpdate(t *testing.T) {
	now := time.Now()
	e := &Engine{home: t.TempDir(), profile: Profile{YAML: DefaultProfile, URL: "https://unit.invalid", Auto: true, FetchedAt: 1}, library: newLibrary()}
	ctx, cancel := context.WithCancel(t.Context())
	e.refreshLibrary(ctx, func(context.Context, string) (downloadedProfile, error) {
		cancel()
		return downloadedProfile{}, context.Canceled
	}, now)
	e.refreshLibrary(t.Context(), func(context.Context, string) (downloadedProfile, error) {
		testLibCall(t, e, libraryRequest{ID: e.library.Active, Action: "auto", Auto: false}, false, nil)
		return downloadedProfile{}, subscriptionError{code: 502}
	}, now)
	if e.profile.Auto || e.library.Entries[0].Schedule.Failures != 0 {
		t.Fatal("canceled download installed stale state")
	}
}
