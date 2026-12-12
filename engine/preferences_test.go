//go:build windows

package engine

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"golang.org/x/sys/windows/registry"
)

func TestExclusiveEntry(t *testing.T) {
	for _, tc := range []struct{ before, next, fail, expect string }{
		{"manual", "system", "", "system:true"},
		{"system", "tun", "", "system:false tun:true"},
		{"tun", "system", "", "tun:false system:true"},
		{"system", "tun", "tun:true", "system:false tun:true system:true"},
		{"tun", "system", "system:true", "tun:false system:true tun:true"},
		{"system", "tun", "system:false", "system:false"},
		{"tun", "manual", "", "tun:false"},
	} {
		var calls []string
		action := func(name string) func(bool) error {
			return func(on bool) error {
				call := fmt.Sprintf("%s:%t", name, on)
				calls = append(calls, call)
				if tc.fail == call {
					return errors.New("failed")
				}
				return nil
			}
		}
		err := transitionEntry(tc.before, tc.next, action("system"), action("tun"))
		if (err != nil) != (tc.fail != "") || strings.Join(calls, " ") != tc.expect {
			t.Errorf("%+v: %v %v", tc, calls, err)
		}
	}
}

func TestGeoRecovery(t *testing.T) {
	p := filepath.Join(t.TempDir(), "GEOIP.dat")
	if err := os.WriteFile(p, []byte("incomplete"), 0600); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if err := installGeo("GEOIP.dat", p); err != nil {
			t.Fatal(err)
		}
	}
	backups, _ := filepath.Glob(p + ".*.bak")
	if len(backups) != 1 {
		t.Fatalf("expected one backup, got %v", backups)
	}
	if old, _ := os.ReadFile(backups[0]); string(old) != "incomplete" {
		t.Fatal("old file was lost")
	}
}

func testPreferences(t *testing.T, e *Engine, request func(string, string, string, int) string) {
	for _, path := range []string{"/procs/filters", "/procs/port", "/procs/config", "/procs/startup", "/procs/entry"} {
		request("POST", path, "{}", 401)
		w := httptest.NewRecorder()
		e.dispatch(w, httptest.NewRequest("POST", path, strings.NewReader("{}")), true)
		if w.Code != 403 {
			t.Errorf("remote access for %s: %d", path, w.Code)
		}
	}
	const path = "/procs/filters"
	request("POST", path, `{"hosts":["*.example.test"],"excludeStatuses":["403"]}`, 200)
	for _, body := range []string{"null", "{}{}", "[]", `{"host":["test"]}`, `{"paths":null}`, `{"apps":[""]}`} {
		request("POST", path, body, 400)
	}
	if !strings.Contains(request("GET", path, "", 200), "*.example.test") {
		t.Error("lost last valid filter")
	}
	request("POST", path, "{}", 200)
	request("POST", "/procs/port", `{"port":12345}`, 400)
	request("POST", "/procs/stop", "{}", 200)
	request("POST", "/procs/port", `{"port":12345}`, 200)
	request("POST", "/procs/port", `{"port":80}`, 400)
	if readPreferredPort(e.home) != 12345 {
		t.Fatal("port preference not saved")
	}
	request("POST", "/procs/entry", `{"mode":"tun"}`, 400)
	request("POST", "/procs/entry", `{"mode":"system"}`, 400)
	for _, mode := range []bool{true, false} {
		yaml := fmt.Sprintf(`mode: rule
geodata-mode: %t
dns:
  enable: true
  nameserver: [223.5.5.5]
proxies: []
proxy-groups:
  - {name: LOCAL, type: select, proxies: [DIRECT, REJECT]}
rules:
  - DOMAIN,one.test,DIRECT
  - DOMAIN,two.test,DIRECT
  - DOMAIN,three.test,REJECT
  - DOMAIN,four.test,LOCAL
  - GEOIP,PRIVATE,DIRECT,no-resolve
  - GEOIP,CN,LOCAL,no-resolve
  - GEOSITE,CN,LOCAL
  - IP-ASN,13335,LOCAL,no-resolve
  - MATCH,DIRECT
`, mode)
		b, _ := json.Marshal(map[string]Profile{"profile": {YAML: yaml}})
		request("POST", "/procs/profile", string(b), 200)
		reply := request("GET", "/procs/config", "", 200)
		if !strings.Contains(reply, "GEOIP,PRIVATE,DIRECT,no-resolve") || e.profile.YAML != yaml {
			t.Errorf("profile changed in geodata-mode %t", mode)
		}
		var v struct{ Data struct{ Revision string } }
		if err := json.Unmarshal([]byte(reply), &v); err != nil {
			t.Fatal(err)
		}
		request("POST", "/procs/config", fmt.Sprintf(`{"revision":"%s","checkOnly":true,"changes":{"mode":"global"}}`, v.Data.Revision), 200)
	}
}

type testStartupStore struct{ value string }

func (k *testStartupStore) GetStringValue(name string) (string, uint32, error) {
	if name != startupValue || k.value == "" {
		return "", 0, registry.ErrNotExist
	}
	return k.value, registry.SZ, nil
}
func (k *testStartupStore) SetStringValue(name, value string) error {
	if name != startupValue {
		return errors.New("unexpected name")
	}
	k.value = value
	return nil
}
func (k *testStartupStore) DeleteValue(name string) error { return k.SetStringValue(name, "") }

func TestLoginStartup(t *testing.T) {
	const app = `"C:\Program Files\Procs\procs.exe"`
	const other = `"D:\portable\procs.exe"`
	k := &testStartupStore{}
	for _, enabled := range []bool{false, true, true, false, false} {
		if err := updateStartupValue(k, app, enabled); err != nil || enabled != (k.value == app) {
			t.Fatalf("startup %t: %v", enabled, err)
		}
	}
	k.value = other
	for _, enabled := range []bool{true, false} {
		if err := updateStartupValue(k, app, enabled); err == nil || k.value != other {
			t.Fatal("unrelated startup value overwritten")
		}
	}
}
