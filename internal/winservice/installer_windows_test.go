package winservice

import (
	"crypto/sha256"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

// Never use real service handles, launcher, registry or ACL changes here.
type fakeInstallKey struct {
	values   map[string]string
	failOnce string
}

func (k *fakeInstallKey) GetStringValue(name string) (string, uint32, error) {
	v, ok := k.values[name]
	if !ok {
		return "", 0, registry.ErrNotExist
	}
	return v, registry.SZ, nil
}
func (k *fakeInstallKey) SetStringValue(name, value string) error {
	if name == k.failOnce {
		k.failOnce = ""
		return windows.ERROR_ACCESS_DENIED
	}
	k.values[name] = value
	return nil
}
func (k *fakeInstallKey) DeleteValue(name string) error { delete(k.values, name); return nil }
func digestOf(s string) string                          { return fmt.Sprintf("%x", sha256.Sum256([]byte(s))) }
func fixtureCheck(path string, dir bool, digest string) error {
	if dir {
		return errUnsafe
	}
	b, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	if digestOf(string(b)) != digest {
		return errDigest
	}
	return nil
}

func deploymentFixture(t *testing.T, legacy bool) (installerPlan, *fakeRegisteredService, *installChange) {
	t.Helper()
	dir := filepath.Join(t.TempDir(), runtimeName)
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	k := &fakeInstallKey{values: map[string]string{}}
	c := &installChange{key: k, before: installRecord{"old UI", digestOf("service 1"), digestOf("core 1")}, after: installRecord{"new UI", digestOf("service 2"), digestOf("core 2")}}
	if err := writeInstallRecord(k, c.before); err != nil {
		t.Fatal(err)
	}
	for file, content := range map[string]string{serviceBinary: "service 1", clientBinary: "core 1", maintenanceBinary: "service 2", corePayload: "core 2"} {
		if err := os.WriteFile(filepath.Join(dir, file), []byte(content), 0600); err != nil {
			t.Fatal(err)
		}
	}
	var err error
	c.service, err = stageBinary(dir, maintenanceBinary, serviceBinary, c.after.service, fixtureCheck)
	if err != nil {
		t.Fatal(err)
	}
	c.core, err = stageBinary(dir, corePayload, clientBinary, c.after.core, fixtureCheck)
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, serviceBinary)
	if legacy {
		path = filepath.Join(filepath.Dir(dir), "Procs Runtime", legacyServiceBinary)
	}
	cfg := mgr.Config{DisplayName: "Procs TUN", Description: "legacy service", ServiceType: windows.SERVICE_WIN32_OWN_PROCESS, ServiceStartName: "LocalSystem", StartType: mgr.StartManual, BinaryPathName: syscall.EscapeArg(path) + " serve " + account}
	f := &fakeRegisteredService{conf: cfg, state: svc.Running}
	p := installerPlan{action: "deploy-on", dir: dir, existing: f, apply: c.apply, undo: c.undo, verifyOld: func(exe string) bool { return exe == path }}
	if legacy {
		p.replacement = func(owner string) (registeredService, error) {
			if owner != account {
				t.Fatal("lost previous service owner")
			}
			return &fakeRegisteredService{state: svc.Stopped, failStart: f.failStart}, nil
		}
	}
	return p, f, c
}

func assertRuntime(t *testing.T, dir string, c *installChange, want installRecord) {
	t.Helper()
	record, err := readInstallRecord(c.key, false)
	if err != nil || record != want {
		t.Fatal("registry not restored", err)
	}
	if fixtureCheck(filepath.Join(dir, serviceBinary), false, want.service) != nil ||
		fixtureCheck(filepath.Join(dir, clientBinary), false, want.core) != nil {
		t.Fatal("unexpected runtime contents")
	}
}

func TestInstallerMigrationAndRepair(t *testing.T) {
	for _, kind := range []string{"legacy", "runtime", "missing", "corrupt", "no-service"} {
		t.Run(kind, func(t *testing.T) {
			p, f, c := deploymentFixture(t, kind == "legacy")
			if kind == "missing" || kind == "corrupt" {
				for _, name := range []string{clientBinary, serviceBinary} {
					path := filepath.Join(p.dir, name)
					if kind == "missing" {
						if err := os.Remove(path); err != nil {
							t.Fatal(err)
						}
					} else if err := os.WriteFile(path, []byte("broken"), 0600); err != nil {
						t.Fatal(err)
					}
				}
			}
			if kind == "no-service" {
				p.action = "deploy-off"
			}
			if err := p.run(); err != nil {
				t.Fatal(err)
			}
			c.core.cleanup(true)
			c.service.cleanup(true)
			assertRuntime(t, p.dir, c, c.after)
			if kind == "no-service" {
				if f.deletes != 1 || f.starts != 0 {
					t.Fatal("explicit opt-out ignored")
				}
			} else if kind == "legacy" {
				if f.stops != 1 || f.deletes != 1 || f.starts != 0 {
					t.Fatal("legacy registration not replaced", f)
				}
			} else if f.stops != 1 || f.starts != 1 || f.deletes != 0 || f.conf.BinaryPathName != syscall.EscapeArg(filepath.Join(p.dir, serviceBinary))+" serve "+account {
				t.Fatal("lost installation account or service", f)
			} else if Name != "FlowLensTun" || f.conf.DisplayName != "FlowLens TUN" || f.conf.Description != serviceConfiguration().Description {
				t.Fatal("service metadata was not migrated", f.conf.DisplayName)
			}
		})
	}
}

type deleteFailure struct{ *fakeRegisteredService }

func (*deleteFailure) Delete() error { return windows.ERROR_ACCESS_DENIED }
func TestInstallerRollback(t *testing.T) {
	for _, reason := range []string{"copy", "keys", "settings", "start", "legacy", "delete", "untrusted", "create", "stopped", "unset"} {
		t.Run(reason, func(t *testing.T) {
			p, f, c := deploymentFixture(t, reason == "legacy")
			old := f.conf
			switch reason {
			case "copy":
				if err := os.Remove(c.service.staged); err != nil {
					t.Fatal(err)
				}
			case "keys":
				c.key.(*fakeInstallKey).failOnce = coreKey
			case "settings":
				f.failUpdate = 1
			case "start":
				f.failStart = 1
			case "legacy":
				p.replacement = func(string) (registeredService, error) {
					return &fakeRegisteredService{state: svc.Stopped, failStart: 1}, nil
				}
			case "delete":
				p.action = "deploy-off"
				p.existing = &deleteFailure{f}
			case "untrusted":
				f.failStart = 1
				p.verifyOld = func(string) bool { return false }
			case "create":
				p.existing = nil
				p.create = func() error { return windows.ERROR_ACCESS_DENIED }
			case "stopped":
				f.state = svc.Stopped
				f.failStart = 1
			case "unset":
				p.action = "remove-service"
				p.existing = &deleteFailure{f}
			}
			err := p.run()
			if err == nil {
				t.Fatal("missing upgrade failure")
			}
			c.core.cleanup(false)
			c.service.cleanup(false)
			assertRuntime(t, p.dir, c, c.before)
			if reason == "untrusted" {
				if !errors.Is(err, errRollback) || f.starts != 1 || f.state != svc.Stopped {
					t.Fatal("started an untrusted old service", err)
				}
				return
			}
			if errors.Is(err, errRollback) || f.conf.BinaryPathName != old.BinaryPathName || f.conf.StartType != mgr.StartManual || (f.state == svc.Running) != (reason != "stopped") {
				t.Fatal("previous state lost", f, err)
			}
		})
	}
}

func TestPreviousServiceMigration(t *testing.T) {
	for _, scenario := range []string{"first-location", "runtime", "invalid", "creation-failure", "deletion-failure", "opt-out"} {
		t.Run(scenario, func(t *testing.T) {
			p, original, files := deploymentFixture(t, true)
			defer files.core.cleanup(true)
			defer files.service.cleanup(true)
			before := original.conf
			replacement := &fakeRegisteredService{state: svc.Stopped}
			p.replacement = func(owner string) (registeredService, error) {
				if owner != account || original.state != svc.Stopped || original.deletes != 0 {
					t.Fatal("must retain the original registration and owner until the new service runs")
				}
				if scenario == "creation-failure" {
					return nil, windows.ERROR_ACCESS_DENIED
				}
				return replacement, nil
			}
			switch scenario {
			case "first-location":
				original.conf.BinaryPathName = syscall.EscapeArg(filepath.Join(filepath.Dir(p.dir), "Procs", legacyServiceBinary)) + " serve " + account
			case "invalid":
				original.conf.BinaryPathName = strings.Replace(before.BinaryPathName, "Procs Runtime", "Unrelated", 1)
			case "deletion-failure":
				p.existing = &deleteFailure{original}
			case "opt-out":
				p.action = "deploy-off"
			}
			err := p.run()
			switch scenario {
			case "invalid":
				if !errors.Is(err, errIdentity) || original.stops != 0 || replacement.starts != 0 {
					t.Fatal("modified unexpected service", err)
				}
			case "creation-failure", "deletion-failure":
				if err == nil || original.state != svc.Running || original.conf.DisplayName != before.DisplayName ||
					(scenario == "deletion-failure" && (replacement.deletes != 1 || replacement.state != svc.Stopped)) {
					t.Fatal("migration rollback failed", err)
				}
				assertRuntime(t, p.dir, files, files.before)
			default:
				if err != nil || original.deletes != 1 || (replacement.state == svc.Running) != (scenario != "opt-out") {
					t.Fatal("unexpected service state", err)
				}
				assertRuntime(t, p.dir, files, files.after)
			}
		})
	}
}

func TestInstallerRejectsUntrustedInputs(t *testing.T) {
	for _, bad := range []string{maintenanceBinary, corePayload, clientBinary, serviceBinary} {
		err := checkInstallTargets(testRuntime, func(path string, _ bool, _ string) error {
			if filepath.Base(path) == bad {
				return errUnsafe
			}
			return nil
		})
		if !errors.Is(err, errUnsafe) {
			t.Errorf("skipped preflight on %s", bad)
		}
	}
	for _, action := range []string{"deploy-on", "deploy-off", "remove-service"} {
		if validAction(action) || !InstallerAction(action) {
			t.Fatalf("installer command leaked to UI: %s", action)
		}
	}
	k := &fakeInstallKey{values: map[string]string{"PendingInstallDir": "ui", "PendingTunServiceSHA256": digestOf("first"), "PendingCoreSHA256": "bad"}}
	if _, err := readInstallRecord(k, true); !errors.Is(err, errDigest) {
		t.Fatal("bad checksum accepted")
	}
	k.values["PendingCoreSHA256"] = digestOf("second")
	if _, err := readInstallRecord(k, true); err != nil {
		t.Fatal(err)
	}
	p, f, c := deploymentFixture(t, false)
	f.conf.ServiceStartName = "LocalService"
	if p.run() == nil || f.stops != 0 {
		t.Fatal("modified unrelated service")
	}
	assertRuntime(t, p.dir, c, c.before)
	if _, err := stageBinary(p.dir, corePayload, clientBinary, digestOf("tampered"), fixtureCheck); !errors.Is(err, errDigest) {
		t.Fatal("tampered payload")
	}
	if _, err := stageBinary(p.dir, corePayload, clientBinary, strings.Repeat("z", 64), fixtureCheck); !errors.Is(err, errDigest) {
		t.Fatal("malformed digest")
	}
}
