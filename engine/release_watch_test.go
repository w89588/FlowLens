package engine

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestPublicReleaseSchedule(t *testing.T) {
	e := &Engine{home: t.TempDir()}
	state := &e.appUpdates
	state.status = appUpdateStatus{Current: Version, Target: "windows-x64", Stage: "idle", Auto: true}
	now := time.Now()
	calls := 0
	var failure bool
	read := func(_ context.Context, gh bool, id int64, w io.Writer) error {
		if gh || id != 0 {
			t.Fatal("scheduler must never invoke gh or download assets")
		}
		calls++
		if failure {
			return errors.New("unreachable")
		}
		_, err := w.Write(releaseFixture("v1.0.0", "FlowLens-1.0.0-windows-x64-setup.exe"))
		return err
	}
	check := func(ts time.Time) { e.scheduledReleaseCheck(t.Context(), ts, read) }
	check(now)
	if calls != 1 || e.updateNotice() != "1.0.0" || state.status.Stage != "available" || state.status.NextCheck != now.Add(12*time.Hour).UnixMilli() {
		t.Fatalf("bad release status %+v", state.status)
	}
	check(now.Add(time.Hour))
	if calls != 1 {
		t.Fatal("checked too soon")
	}
	failure = true
	check(now.Add(12 * time.Hour))
	if calls != 2 || e.updateNotice() != "1.0.0" || state.status.Message == "" {
		t.Fatal("transient failure lost verified offer")
	}
	check(now.Add(12*time.Hour + 29*time.Minute))
	if calls != 2 {
		t.Fatal("no failure backoff")
	}
	check(now.Add(13 * time.Hour))
	if calls != 3 {
		t.Fatal("no retry")
	}
	state.status.Stage = "ready"
	check(now.Add(24 * time.Hour))
	if calls != 3 {
		t.Fatal("overwrote verified package")
	}
	state.status.Stage = "idle"
	if _, err := e.runUpdate(t.Context(), "auto-off", false, false, ""); err == nil {
		t.Fatal("toggle must be explicit")
	}
	if _, err := e.runUpdate(t.Context(), "auto-off", false, true, ""); err != nil {
		t.Fatal(err)
	}
	check(now.Add(48 * time.Hour))
	if calls != 3 {
		t.Fatal("disabled watcher made request")
	}
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	other := &Engine{home: e.home, lifecycle: ctx}
	other.StartReleaseChecks()
	if other.appUpdates.status.Auto {
		t.Fatal("did not retain preference")
	}
	cancel()
}

func TestPortableUpdates(t *testing.T) {
	name := "FlowLens-1.1.0-windows-x64"
	s := appUpdateStatus{Target: "windows-x64", Portable: true, Current: "1.0.0"}
	s, err := parseAppRelease(releaseFixture("v1.1.0", name+"-setup.exe", name+".zip"), s)
	if err != nil || s.Name != name+".zip" || s.assetID != 12 {
		t.Fatal("incorrect portable asset", s, err)
	}
	var buf bytes.Buffer
	z := zip.NewWriter(&buf)
	for _, file := range []string{"FlowLens.exe", "flowlens-core.exe", "flowlens-tun.exe"} {
		f, err := z.Create(name + "/" + file)
		if err != nil {
			t.Fatal(err)
		}
		if _, err = f.Write([]byte("test")); err != nil {
			t.Fatal(err)
		}
	}
	if err = z.Close(); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), s.Name)
	if err = os.WriteFile(path, buf.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	h := sha256.Sum256(buf.Bytes())
	s.SHA256 = hex.EncodeToString(h[:])
	s.Size = int64(buf.Len())
	if signed, err := verifyUpdateFile(path, s); err != nil || signed {
		t.Fatal("portable package rejected or marked signed", err)
	}
}

func TestPublishedReleaseMissingAsset(t *testing.T) {
	e := &Engine{}
	e.appUpdates.status = appUpdateStatus{Target: "windows-x64", Current: Version, Auto: true}
	e.scheduledReleaseCheck(t.Context(), time.Now(), func(_ context.Context, _ bool, _ int64, w io.Writer) error {
		_, err := w.Write(releaseFixture("v9.1.2"))
		return err
	})
	s := e.appUpdates.status
	if e.updateNotice() != "9.1.2" || s.Stage != "published" || s.SHA256 != "" || s.assetID != 0 {
		t.Fatalf("unsupported package mishandled %+v", s)
	}
}

func TestManualReleaseCheckKeepsReadyPackage(t *testing.T) {
	e := &Engine{}
	state := &e.appUpdates
	const asset = "FlowLens-9.1.2-windows-x64-setup.exe"
	fixture := releaseFixture("v9.1.2", asset)
	ready, err := parseAppRelease(fixture, appUpdateStatus{Target: "windows-x64", Current: Version})
	if err != nil {
		t.Fatal(err)
	}
	ready.Stage, ready.Signed, ready.Received = "ready", true, ready.Size
	check := func(data []byte) appUpdateStatus {
		state.mu.Lock()
		defer state.mu.Unlock()
		state.status = ready
		return e.checkReleaseLocked(t.Context(), false, false, time.Now(), func(_ context.Context, _ bool, _ int64, w io.Writer) error {
			if data == nil {
				return errors.New("offline")
			}
			_, err := w.Write(data)
			return err
		})
	}
	for _, data := range [][]byte{nil, fixture} {
		s := check(data)
		if s.Stage != "ready" || !s.Signed || s.Received != ready.Size || s.SHA256 != ready.SHA256 || (data == nil) != (s.Message != "") {
			t.Fatalf("lost verified package: %+v", s)
		}
	}
	different := bytes.Replace(fixture, []byte("sha256:ab"), []byte("sha256:cd"), 1)
	if s := check(different); s.Stage != "available" || s.Signed || s.SHA256 == ready.SHA256 {
		t.Fatal("verified state survived replaced package")
	}
	if s := check(releaseFixture("v9.1.2")); s.Stage != "published" || s.Signed {
		t.Fatal("verified state survived withdrawn package")
	}
}
