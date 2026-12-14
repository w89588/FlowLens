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

func TestEntryTransitions(t *testing.T) {
	for _, tc := range []struct{ before, next, fail, expect string }{
		{"manual", "system", "", "system:true"},
		{"manual", "both", "", "system:true tun:true"},
		{"system", "both", "", "tun:true"},
		{"tun", "both", "", "system:true"},
		{"both", "both", "", ""},
		{"both", "tun", "", "system:false"},
		{"both", "system", "", "tun:false"},
		{"both", "manual", "", "system:false tun:false"},
		{"both", "manual", "system:false", "system:false tun:false"},
		{"system", "both", "tun:true", "tun:true"},
		{"tun", "both", "system:true", "system:true"},
		{"system", "tun", "", "tun:true system:false"},
		{"tun", "system", "", "system:true tun:false"},
		{"manual", "both", "tun:true", "system:true tun:true system:false"},
		{"system", "tun", "system:false", "tun:true system:false tun:false"},
		{"tun", "system", "tun:false", "system:true tun:false system:false"},
	} {
		var calls []string
		action := func(name string, on bool) error {
			call := fmt.Sprintf("%s:%t", name, on)
			calls = append(calls, call)
			if tc.fail == call {
				return errors.New("failed")
			}
			return nil
		}
		from, _ := parseEntry(tc.before)
		to, _ := parseEntry(tc.next)
		err := transitionEntry(from, to, action)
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
	for _, path := range []string{"/flowlens/filters", "/flowlens/port", "/flowlens/config", "/flowlens/startup", "/flowlens/entry", "/flowlens/system", "/flowlens/tun"} {
		request("POST", path, "{}", 401)
		w := httptest.NewRecorder()
		e.dispatch(w, httptest.NewRequest("POST", path, strings.NewReader("{}")), true)
		if w.Code != 403 {
			t.Errorf("remote access for %s: %d", path, w.Code)
		}
	}
	const path = "/flowlens/filters"
	request("POST", path, `{"hosts":["*.example.test"],"excludeStatuses":["403"]}`, 200)
	for _, body := range []string{"null", "{}{}", "[]", `{"host":["test"]}`, `{"paths":null}`, `{"apps":[""]}`} {
		request("POST", path, body, 400)
	}
	if !strings.Contains(request("GET", path, "", 200), "*.example.test") {
		t.Error("lost last valid filter")
	}
	request("POST", path, "{}", 200)
	request("POST", "/flowlens/port", `{"port":12345}`, 400)
	request("POST", "/flowlens/stop", "{}", 200)
	request("POST", "/flowlens/port", `{"port":12345}`, 200)
	request("POST", "/flowlens/port", `{"port":80}`, 400)
	if readPreferredPort(e.home) != 12345 {
		t.Fatal("port preference not saved")
	}
	request("POST", "/flowlens/entry", `{"mode":"tun"}`, 400)
	request("POST", "/flowlens/entry", `{"mode":"system"}`, 400)
	request("POST", "/flowlens/entry", `{"mode":"both"}`, 400)
	request("POST", "/flowlens/entry", `{"mode":"unknown"}`, 400)
	request("POST", "/flowlens/system", `{"enabled":true}`, 400)
	request("POST", "/flowlens/tun", `{"enabled":true}`, 400)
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
		request("POST", "/flowlens/profile", string(b), 200)
		reply := request("GET", "/flowlens/config", "", 200)
		if !strings.Contains(reply, "GEOIP,PRIVATE,DIRECT,no-resolve") || e.profile.YAML != yaml {
			t.Errorf("profile changed in geodata-mode %t", mode)
		}
		var v struct{ Data struct{ Revision string } }
		if err := json.Unmarshal([]byte(reply), &v); err != nil {
			t.Fatal(err)
		}
		request("POST", "/flowlens/config", fmt.Sprintf(`{"revision":"%s","checkOnly":true,"changes":{"mode":"global"}}`, v.Data.Revision), 200)
	}
}

type testStartupStore struct{ value, legacy string }

func (k *testStartupStore) GetStringValue(name string) (string, uint32, error) {
	if name == oldStartupValue && k.legacy != "" {
		return k.legacy, registry.SZ, nil
	}
	if name != startupValue || k.value == "" {
		return "", 0, registry.ErrNotExist
	}
	return k.value, registry.SZ, nil
}
func (k *testStartupStore) SetStringValue(name, value string) error {
	if name == oldStartupValue {
		k.legacy = value
		return nil
	}
	if name != startupValue {
		return errors.New("unexpected name")
	}
	k.value = value
	return nil
}
func (k *testStartupStore) DeleteValue(name string) error { return k.SetStringValue(name, "") }

func TestLoginStartup(t *testing.T) {
	const app = `"C:\Program Files\Procs\FlowLens.exe"`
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

func TestStartupRename(t *testing.T) {
	const cmd = `"E:\中文 安装\Procs\FlowLens.exe"`
	const old = `"e:\中文 安装\Procs\procs.exe"`
	for _, name := range []string{old, cmd} {
		k := &testStartupStore{legacy: name}
		if err := migrateStartupValue(k, cmd); err != nil || k.legacy != "" || k.value != cmd {
			t.Fatal("failed to move the previous Run value", k, err)
		}
	}
	k := &testStartupStore{legacy: old, value: cmd + " --capture"}
	if err := migrateStartupValue(k, cmd); err != nil || k.legacy != old || k.value != cmd+" --capture" {
		t.Fatal("overwrote another Run entry", k, err)
	}
	for initial, want := range map[string]string{"": "", old: cmd, cmd: cmd, old + " --capture": old + " --capture", `"D:\Other\procs.exe"`: `"D:\Other\procs.exe"`} {
		k := &testStartupStore{value: initial}
		for range 2 {
			if err := migrateStartupValue(k, cmd); err != nil || k.value != want {
				t.Fatalf("auto migration %q: %v, got %q, want %q", initial, err, k.value, want)
			}
		}
	}
	for _, enable := range []bool{true, false} {
		k := &testStartupStore{value: old}
		if err := updateStartupValue(k, cmd, enable); err != nil || (enable && k.value != cmd) || (!enable && k.value != "") {
			t.Fatalf("legacy startup migration %t: %v, %s", enable, err, k.value)
		}
		for _, unrelated := range []string{old + " --capture", cmd + " --capture", `"D:\其他\procs.exe"`, `"D:\其他\FlowLens.exe"`} {
			k.value = unrelated
			if err := updateStartupValue(k, cmd, enable); err == nil || k.value != unrelated {
				t.Fatalf("overwrote unrelated startup %s", unrelated)
			}
		}
	}
}
