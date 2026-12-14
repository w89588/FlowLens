package engine

import (
	"bufio"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
	"time"

	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

func TestNetworkHealthRejectPrivateTargets(t *testing.T) {
	for _, host := range []string{"http://example.com", "https://u:p@host.dev/path?a=token", "127.0.0.1", "0x7f.0x0.0x0.0x1", "host.lan", "host.local.", "host.invalid", "corp.internal", "one", "host.dev:8080", "host.dev?query", "host.dev#x", "localhost", "192.168.0.1.nip.io/", "x.example.com\nx:hello"} {
		if _, err := healthDomain(host); err == nil {
			t.Errorf("allowed %q", host)
		}
	}
	if v, err := healthDomain("ExAmPle.Com."); v != "example.com" || err != nil {
		t.Fatal(v, err)
	}
	for _, ip := range []string{"::1", "127.0.0.1", "10.0.0.1", "100.64.0.1", "168.63.129.16", "169.254.169.254", "0.1.0.2", "192.0.0.1", "198.18.0.1", "203.0.113.1", "240.0.0.1", "fe80::1", "fd00::1", "64:ff9b::7f00:1", "2002:7f00:1::", "::ffff:10.20.3.4", "2001:db8::2"} {
		a := netip.MustParseAddr(ip)
		if healthPublic(a) {
			t.Errorf("allowed %s", ip)
		}
		r := healthResolve(context.Background(), "default", "example.com", func(context.Context, string) ([]netip.Addr, error) {
			return []netip.Addr{netip.MustParseAddr("8.8.8.8"), a}, nil
		})
		if r.Issue == "" || len(r.Addresses) != 0 {
			t.Errorf("allowed mixed %s", ip)
		}
	}
	for _, ip := range []string{"8.8.8.8", "2606:4700:4700::1111"} {
		if !healthPublic(netip.MustParseAddr(ip)) {
			t.Errorf("refused %s", ip)
		}
	}
	r := healthResolve(context.Background(), "default", "example.com", func(context.Context, string) ([]netip.Addr, error) { return nil, errors.New("secret endpoint token") })
	if strings.Contains(r.Issue, "secret") {
		t.Fatal("resolver error disclosed")
	}
}

func TestNetworkHealthOnlyAuthorizedLocalUser(t *testing.T) {
	e := &Engine{}
	for _, input := range []string{
		`{"action":"site","domain":"example.com","nodes":["DIRECT"]}`,
		`{"action":"site","domain":"example.com","resolver":"default","nodes":["one","two","three","four"],"confirm":true}`,
		`{"action":"dns","domain":"example.com","resolver":"https://127.0.0.1","confirm":true}`,
		`{"action":"dns","domain":"example.com","resolver":"default","confirm":true,"headers":"secret"}`,
		`{"action":"connect","domain":"example.com","nodes":["DIRECT"],"confirm":true}`,
		`{"action":"anything","confirm":true}`,
		`{"action":"dns","domain":"localhost","resolver":"default","confirm":true}`,
		`{"action":"site","nodes":["DIRECT"],"domain":"example.com","confirm":true} {}`,
	} {
		w := httptest.NewRecorder()
		e.networkHealthAPI(w, httptest.NewRequest("POST", "/flowlens/network-health", strings.NewReader(input)))
		if w.Code != 400 || strings.Contains(w.Body.String(), "secret") {
			t.Fatal(w.Code, w.Body.String())
		}
	}
	for _, verb := range []string{"GET", "POST"} {
		w := httptest.NewRecorder()
		e.dispatch(w, httptest.NewRequest(verb, "/flowlens/network-health", nil), true)
		if w.Code != 403 {
			t.Fatal("paired client was not rejected", w.Code)
		}
	}
	now := time.Now()
	if !e.health.beginProbe(now) || e.health.beginProbe(now.Add(time.Hour)) {
		t.Fatal("concurrent probe allowed")
	}
	e.health.endProbe()
	if e.health.beginProbe(now.Add(11*time.Second)) || !e.health.beginProbe(now.Add(12*time.Second)) {
		t.Fatal("bad cooldown")
	}
}

func TestNetworkHealthAppAccounting(t *testing.T) {
	now := time.Now()
	h := networkHealth{since: now, sampleTime: now}
	live := &statistic.TrackerInfo{Metadata: &C.Metadata{Process: "app.exe"}}
	short := &statistic.TrackerInfo{Metadata: &C.Metadata{ProcessPath: `C:\Users\private\app.exe`, Host: "private.example.com"}}
	h.join("internal", &statistic.TrackerInfo{Metadata: &C.Metadata{Type: C.INNER}})
	h.join("short", short)
	h.join("live", live)
	live.UploadTotal.Add(1024)
	short.DownloadTotal.Add(1000)
	active := func(id string) bool { return id == "live" }
	h.sample(now.Add(time.Second), active)
	apps := h.appSnapshot()["apps"].([]appCounter)
	if len(apps) != 1 || apps[0] != (appCounter{App: "app.exe", Up: 1024, Down: 1000, Upload: 1024, Download: 1000, Active: 1}) {
		t.Fatal(apps)
	}
	live.UploadTotal.Add(8)
	short.DownloadTotal.Add(4)
	h.sample(now.Add(3*time.Second), active)
	a := h.appSnapshot()["apps"].([]appCounter)[0]
	if a.Upload != 1032 || a.Download != 1004 || a.Up != 4 || a.Down != 2 || len(h.flows) != 1 {
		t.Fatal(a)
	}
	b, _ := json.Marshal(h.appSnapshot())
	if strings.Contains(string(b), "private") {
		t.Fatal("path or host exposed")
	}
	for i := 0; i < 30; i++ {
		h.recordDelay(h.generation(), "node", C.DelayHistory{Time: now.Add(time.Duration(i) * time.Second), Delay: uint16(i)})
	}
	if v := h.records["node"]; len(v) != 20 || v[0].Delay != 10 || v[19].Delay != 29 {
		t.Fatal(v)
	}
}

func TestNetworkHealthNodeGeneration(t *testing.T) {
	h := &networkHealth{}
	before := h.generation()
	h.recordDelay(before, "node", C.DelayHistory{Time: time.Now(), Delay: 20})
	h.resetNodeHistory()
	after := h.generation()
	h.recordDelay(before, "node", C.DelayHistory{Time: time.Now(), Delay: 45})
	h.recordDelay(after, "node", C.DelayHistory{Time: time.Now(), Delay: 80})
	if len(h.records["node"]) != 1 || h.records["node"][0].Delay != 80 {
		t.Fatal("old or late result leaked into a different profile")
	}
}

func TestNetworkHealthTraceBound(t *testing.T) {
	ip, region := readTrace(strings.NewReader("agent=secret\nip=1.1.1.1\nloc=SG\nhost=private\n"))
	if ip != "1.1.1.1" || region != "SG" {
		t.Fatal(ip, region)
	}
	for _, bad := range []string{"ip=127.0.0.1\nloc=secret\n", "ip=1.1.1.1\nloc=SG\n" + strings.Repeat("x", 4096)} {
		ip, region = readTrace(strings.NewReader(bad))
		if ip != "" || region != "" {
			t.Fatal("invalid trace accepted")
		}
	}
}

// Exercise the real TLS client, HTTP parser and timing code using net.Pipe.
// Neither a local TCP listener nor an external network is needed.
func TestNetworkHealthHTTPSNoFollowOrForward(t *testing.T) {
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	cert := x509.Certificate{SerialNumber: big.NewInt(7), DNSNames: []string{"example.com", exitDomain, connectivityDomain}, NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour), ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	der, err := x509.CreateCertificate(rand.Reader, &cert, &cert, pub, priv)
	if err != nil {
		t.Fatal(err)
	}
	parsed, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	roots := x509.NewCertPool()
	roots.AddCert(parsed)
	dst := netip.MustParseAddr("1.1.1.1")
	for _, tt := range []struct {
		action, host, path string
		code               int
	}{{"site", "example.com", "/", 302}, {"connect", connectivityDomain, "/generate_204", 204}, {"exit", exitDomain, "/cdn-cgi/trace", 200}, {"site", "wrong.com", "/", 0}} {
		t.Run(tt.action+tt.host, func(t *testing.T) {
			done := make(chan error, 1)
			attempts := 0
			dial := func(ctx context.Context, ip netip.Addr) (net.Conn, error) {
				attempts++
				if ip != dst {
					t.Fatal(ip)
				}
				a, b := net.Pipe()
				go func() {
					defer b.Close()
					b.SetDeadline(time.Now().Add(3 * time.Second))
					c := tls.Server(b, &tls.Config{Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: priv}}})
					req, err := http.ReadRequest(bufio.NewReader(c))
					if tt.code == 0 && err != nil {
						done <- nil
						return
					}
					if err != nil {
						done <- err
						return
					}
					if req.Host != tt.host || req.RequestURI != tt.path || req.Method != map[bool]string{true: "GET", false: "HEAD"}[tt.action == "exit"] || req.Header.Get("Authorization") != "" || req.Header.Get("Cookie") != "" || req.Header.Get("Referer") != "" || c.ConnectionState().ServerName != tt.host {
						done <- errors.New("unexpected HTTP request")
						return
					}
					body := ""
					if tt.action == "exit" {
						body = "ip=9.9.9.9\nloc=JP\nagent=secret\n"
					}
					_, err = fmt.Fprintf(c, "HTTP/1.1 %d Result\r\nLocation: http://127.0.0.1/private\r\nSet-Cookie: session=secret\r\nContent-Length: %d\r\n\r\n%s", tt.code, len(body), body)
					done <- err
				}()
				return a, nil
			}
			row := probeHTTPS(context.Background(), dial, tt.host, dst, tt.action, roots)
			if err := <-done; err != nil && err != io.ErrClosedPipe {
				t.Fatal(err)
			}
			if attempts != 1 || row.Code != tt.code || row.Connect == nil {
				t.Fatal(attempts, row)
			}
			if tt.code != 0 && (row.TLS == nil || row.First == nil || row.Issue != "") {
				t.Fatal(row)
			}
			if tt.code == 0 && !strings.Contains(row.Issue, "TLS") {
				t.Fatal("certificate accepted")
			}
			if tt.action == "exit" && (row.IP != "9.9.9.9" || row.Region != "JP") {
				t.Fatal(row)
			}
			b, _ := json.Marshal(row)
			if strings.Contains(string(b), "secret") || strings.Contains(string(b), "private") {
				t.Fatal("response data disclosed")
			}
		})
	}
}
