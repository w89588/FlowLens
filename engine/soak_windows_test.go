//go:build windows && flowlens_soak

package engine

import (
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// Opt-in local exercise. Never use a system proxy, a remote service, a real
// profile or a certificate store. Keep the rate bounded for laptop runs.
func TestLocalCaptureSoak(t *testing.T) {
	e, err := New(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer e.Close()
	e.insights.mu.Lock()
	e.insights.data.Enabled = true
	e.insights.mu.Unlock()
	if err = e.start(0, false); err != nil {
		t.Fatal(err)
	}
	if err = e.setCapture(Capture{Mode: "all"}); err != nil {
		t.Fatal(err)
	}
	p := archivePolicy{Mode: "matched", Filter: displayFilters{"paths": {"/allowed/"}}}
	if _, err = e.workspaceCommand(workspaceRequest{Action: "enable", Enabled: true, Policy: &p}); err != nil {
		t.Fatal(err)
	}
	proxy, _ := url.Parse("http://127.0.0.1:" + strconv.Itoa(int(e.proxyPort.Load())))
	tr := &http.Transport{Proxy: http.ProxyURL(proxy), DisableKeepAlives: true}
	defer tr.CloseIdleConnections()
	cli := &http.Client{Transport: tr, Timeout: 5 * time.Second}
	body := strings.Repeat("x", 2048)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, body) }))
	defer server.Close()
	var ok, failed atomic.Int64
	report := func() {
		runtime.GC()
		var m runtime.MemStats
		runtime.ReadMemStats(&m)
		t.Logf("ok=%d failed=%d heapMiB=%.1f goroutines=%d capture=%v", ok.Load(), failed.Load(), float64(m.HeapAlloc)/(1<<20), runtime.NumGoroutine(), e.captureWorkspace.archiveStatus())
	}
	report()
	const workers = 8
	rounds := 300
	if value := os.Getenv("FLOWLENS_SOAK_ROUNDS"); value != "" {
		n, err := strconv.Atoi(value)
		if err != nil || n < 50 || n > 144000 {
			t.Fatal("FLOWLENS_SOAK_ROUNDS must be between 50 and 144000")
		}
		rounds = n
	}
	var wg sync.WaitGroup
	for id := range workers {
		wg.Go(func() {
			pace := time.NewTicker(200 * time.Millisecond)
			defer pace.Stop()
			kind := "denied"
			if id%2 == 0 {
				kind = "allowed"
			}
			for n := range rounds {
				<-pace.C
				resp, problem := cli.Get(fmt.Sprintf("%s/%s/%d/%d", server.URL, kind, id, n))
				if problem != nil {
					failed.Add(1)
					continue
				}
				count, problem := io.Copy(io.Discard, resp.Body)
				resp.Body.Close()
				if problem != nil || count != 2048 || resp.StatusCode != 200 {
					failed.Add(1)
				} else {
					ok.Add(1)
				}
			}
		})
	}
	done := make(chan struct{})
	go func() { wg.Wait(); close(done) }()
	sample := time.NewTicker(2 * time.Second)
	defer sample.Stop()
	lastGraph := ""
	ticks := 0
traffic:
	for {
		select {
		case <-done:
			break traffic
		case <-sample.C:
			lastGraph = e.topologyView(lastGraph).Revision
			if lastGraph == "" {
				t.Error("empty topology revision")
			}
			if _, err := e.workspaceCommand(workspaceRequest{Action: "list", Progressive: true, Limit: 30}); err != nil {
				t.Error(err)
			}
			ticks++
			if ticks%5 == 0 {
				report()
			}
		}
	}
	deadline := time.Now().Add(8 * time.Second)
	for (e.captureWorkspace.stats.written.Load() < uint64(workers*rounds/2) || e.captureWorkspace.stats.filtered.Load() < uint64(workers*rounds/2)) && time.Now().Before(deadline) {
		time.Sleep(100 * time.Millisecond)
	}
	report()
	for _, term := range []string{"/denied/", "/allowed/"} {
		view, problem := e.workspaceCommand(workspaceRequest{Action: "list", Search: term})
		if problem != nil {
			t.Fatal(problem)
		}
		want := 0
		if term == "/allowed/" {
			want = workers * rounds / 2
		}
		if count := view.(map[string]any)["total"]; count != want {
			t.Errorf("archive count for %s is %v, expected %d", term, count, want)
		}
	}
	stats := &e.captureWorkspace.stats
	if stats.filtered.Load() != uint64(workers*rounds/2) || stats.written.Load() != uint64(workers*rounds/2) || stats.missed.Load() != 0 || stats.overflow.Load() != 0 {
		t.Error("unexpected archive filtering or queue totals")
	}
	e.insights.sample(time.Now())
	e.insights.mu.Lock()
	var total, apps, hosts, nodes volume
	accumulate := func(out *volume, v volume) { out.Up += v.Up; out.Down += v.Down }
	for _, d := range e.insights.data.Days {
		accumulate(&total, d.Total)
		for _, v := range d.Apps {
			accumulate(&apps, v)
		}
		for _, v := range d.Hosts {
			accumulate(&hosts, v)
		}
		for _, v := range d.Nodes {
			accumulate(&nodes, v)
		}
	}
	e.insights.mu.Unlock()
	t.Logf("flow totals=%+v apps=%+v hosts=%+v nodes=%+v", total, apps, hosts, nodes)
	if total.Down < int64(workers*rounds*2048) || total.Up == 0 || total != apps || total != hosts || total != nodes {
		t.Error("short flows missing or dimensions diverged")
	}
	e.app.Service.ClearSessions()
	e.history.clear()
	e.timings.clear()
	t.Log("after clearing live history, encrypted archive retained")
	report()
	if failed.Load() != 0 || ok.Load() != int64(workers*rounds) || e.captureWorkspace.stats.failed.Load() != 0 {
		t.Fatal("loopback traffic or archive failed")
	}
}
