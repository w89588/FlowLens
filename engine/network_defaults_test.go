package engine

import (
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	C "github.com/metacubex/mihomo/constant"
)

func TestTUNPlatformDefaults(t *testing.T) {
	for _, tc := range []struct {
		name, saved, stack    string
		android, dns, warning bool
		want                  C.TUNStack
	}{
		{"android", "", "gvisor", true, false, false, C.TunGvisor},
		{"desktop", "", "mixed", false, true, false, C.TunMixed},
		{"missing stack", `{"mtu":1420}`, "gvisor", true, false, false, C.TunGvisor},
		{"legacy mixed", `{"stack":"mixed","dnsHijack":true}`, "mixed", true, true, false, C.TunMixed},
		{"explicit system", `{"stack":"system"}`, "system", true, false, false, C.TunSystem},
		{"invalid stack", `{"stack":"invalid","mtu":1320}`, "gvisor", true, false, true, C.TunGvisor},
		{"invalid file", "null", "gvisor", true, false, true, C.TunGvisor},
	} {
		t.Run(tc.name, func(t *testing.T) {
			e := &Engine{home: t.TempDir()}
			if tc.saved != "" {
				if err := os.WriteFile(filepath.Join(e.home, "tun.json"), []byte(tc.saved), 0600); err != nil {
					t.Fatal(err)
				}
			}
			e.loadTunPrefsWith(tunDefaultsFor(tc.android))
			opts := e.tunOptions()
			if e.tunPrefs.Stack != tc.stack || opts.Stack != tc.want || (len(opts.DNSHijack) > 0) != tc.dns || (e.warning != "") != tc.warning {
				t.Fatalf("unexpected settings %+v, warning %q", e.tunPrefs, e.warning)
			}
			if (tc.saved == "" || tc.warning) && opts.MTU != 1500 {
				t.Fatal("bad default MTU", opts.MTU)
			}
		})
	}
}

func TestTUNStackSurvivesSave(t *testing.T) {
	for _, stack := range []string{"gvisor", "mixed", "system"} {
		e := &Engine{home: t.TempDir()}
		e.loadTunPrefsWith(tunDefaultsFor(true))
		e.tunPrefs.Stack = stack
		for _, tc := range []struct {
			body string
			want int
		}{
			{`{"mtu":1420,"exclude":["10.0.0.0/8"]}`, 200},
			{`{"mtu":1500}{}`, 400},
			{`{"stack":"bad","mtu":1500}`, 400},
		} {
			res := httptest.NewRecorder()
			e.networkAPI(res, httptest.NewRequest("POST", "/flowlens/network", strings.NewReader(tc.body)))
			if res.Code != tc.want {
				t.Fatalf("unexpected reply %d: %s", res.Code, res.Body)
			}
		}
		e.loadTunPrefsWith(tunDefaultsFor(true))
		if p := e.tunPrefs; p.Stack != stack || p.MTU != 1420 || len(p.Exclude) != 1 || p.Exclude[0] != "10.0.0.0/8" {
			t.Fatal("changed settings on restart", p)
		}
	}
}
