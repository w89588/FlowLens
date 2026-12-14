package winservice

import (
	"encoding/json"
	"errors"
	"strings"
	"syscall"
	"testing"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

func TestServiceRegistrationIdentityAndStatus(t *testing.T) {
	empty := registrationStatus(registration{}, testRuntime, account)
	if empty.Installed || empty.Running || empty.Authorized || !empty.Manageable {
		t.Fatal(empty)
	}
	cfg := mgr.Config{ServiceType: windows.SERVICE_WIN32_OWN_PROCESS, ServiceStartName: "LocalSystem", StartType: mgr.StartAutomatic, BinaryPathName: syscall.EscapeArg(testService) + " serve " + account}
	reg := registration{exists: true, config: cfg, status: svc.Status{State: svc.Running, ProcessId: 99}}
	status := registrationStatus(reg, testRuntime, account)
	if !status.Installed || !status.Running || !status.Authorized || !status.Manageable {
		t.Fatal(status)
	}
	raw, err := json.Marshal(status)
	if err != nil || strings.Contains(string(raw), account) || strings.Contains(string(raw), "Program Files") || !strings.Contains(string(raw), `"authorized":true`) {
		t.Fatal("unexpected status JSON", string(raw))
	}
	other := registrationStatus(reg, testRuntime, "S-1-5-21-123-456-789-1002")
	if !other.Manageable || other.Authorized || !other.Installed || !other.Running {
		t.Fatal("wrong SID accepted", other)
	}
	for _, apply := range []func(*mgr.Config){
		func(c *mgr.Config) { c.BinaryPathName += " extra" },
		func(c *mgr.Config) {
			c.BinaryPathName = strings.Replace(c.BinaryPathName, "FlowLens Runtime", "FlowLens", 1)
		},
		func(c *mgr.Config) { c.BinaryPathName = strings.Replace(c.BinaryPathName, account, "S-1-5-18", 1) },
		func(c *mgr.Config) { c.ServiceType = windows.SERVICE_WIN32_SHARE_PROCESS },
		func(c *mgr.Config) { c.ServiceStartName = "LocalService" },
	} {
		candidate := reg
		apply(&candidate.config)
		if got := registrationStatus(candidate, testRuntime, account); got.Manageable || got.Authorized || got.Running {
			t.Fatal("unsafe service identity", got)
		}
	}
	reg.status.State = svc.Stopped
	stopped := registrationStatus(reg, testRuntime, account)
	if !stopped.Manageable || !stopped.Installed || stopped.Running {
		t.Fatal(stopped)
	}
	reg.status.State = svc.StopPending
	if registrationStatus(reg, testRuntime, account).Manageable {
		t.Fatal("allowed transitional operation")
	}
}

func TestServiceRequestsValidateThenVerify(t *testing.T) {
	absent := Status{Manageable: true, Message: "absent"}
	installed := Status{Manageable: true, Installed: true, Running: true, Authorized: true, Message: "installed"}
	broken := Status{Manageable: true, Installed: true, Message: "stopped"}
	disabled := Status{Message: "portable"}
	for _, tc := range []struct {
		action        string
		before, after Status
		launchErr     error
		launch, ok    bool
	}{
		{"install", absent, installed, nil, true, true},
		{"repair", broken, installed, nil, true, true},
		{"uninstall", installed, absent, nil, true, true},
		{"uninstall", absent, absent, nil, false, true},
		{"install", installed, installed, nil, false, false},
		{"repair", disabled, installed, nil, false, false},
		{"install", absent, disabled, nil, true, false},
		{"install", absent, broken, nil, true, false},
		{"uninstall", installed, installed, nil, true, false},
		{"install", absent, installed, elevationError(windows.ERROR_CANCELLED), true, false},
		{"repair", installed, installed, errTimeout, true, false},
	} {
		launched := false
		check := func() (string, Status) {
			if launched {
				return testRuntime, tc.after
			}
			return testRuntime, tc.before
		}
		launch := func(dir, action string) error {
			if launched || dir != testRuntime || action != tc.action {
				t.Fatal("unexpected launch")
			}
			launched = true
			return tc.launchErr
		}
		err := requestService(tc.action, check, launch)
		if (err == nil) != tc.ok || launched != tc.launch || tc.launchErr != nil && !errors.Is(err, tc.launchErr) {
			t.Fatalf("%+v %v", tc, err)
		}
	}
}

func TestServiceElevationProtocolWithoutLaunching(t *testing.T) {
	for _, bad := range []string{"", "stop", "serve", "check-runtime", "repair ", "uninstall --override", "install\x00", `D:\user\service.exe`} {
		if requestService(bad, nil, nil) == nil {
			t.Fatal("unexpected operation")
		}
		if _, err := elevationInfo(testRuntime, bad); err == nil {
			t.Fatal("unexpected helper arguments")
		}
	}
	for _, action := range []string{"install", "repair", "uninstall"} {
		info, err := elevationInfo(testRuntime, action)
		if err != nil {
			t.Fatal(err)
		}
		if unsafe.Sizeof(uintptr(0)) == 8 && (info.size != 112 || unsafe.Offsetof(info.process) != 104) {
			t.Fatal("bad x64 SHELLEXECUTEINFO layout")
		}
		if windows.UTF16PtrToString(info.file) != testService || windows.UTF16PtrToString(info.directory) != testRuntime ||
			windows.UTF16PtrToString(info.verb) != "runas" || windows.UTF16PtrToString(info.parameters) != action ||
			info.mask&seeMaskNoCloseProcess == 0 || info.show != windows.SW_HIDE {
			t.Fatal("unexpected elevation command")
		}
	}
	if !strings.Contains(elevationError(windows.ERROR_CANCELLED).Error(), "取消") || !errors.Is(elevationError(windows.WAIT_TIMEOUT), errTimeout) {
		t.Fatal("missing UAC failure details")
	}
	for _, e := range []error{nil, errIdentity, errUnsafe, errDigest, errTimeout, windows.ERROR_ACCESS_DENIED, errors.New("other")} {
		got := managementResult(uint32(ManagementExitCode(e)))
		if (e == nil) != (got == nil) {
			t.Fatal("missing helper return status", e)
		}
	}
}

type fakeRegisteredService struct {
	conf                            mgr.Config
	state                           svc.State
	failUpdate, failStart           int
	updates, starts, stops, deletes int
}

func (s *fakeRegisteredService) Config() (mgr.Config, error) { return s.conf, nil }
func (s *fakeRegisteredService) Query() (svc.Status, error)  { return svc.Status{State: s.state}, nil }
func (s *fakeRegisteredService) Control(cmd svc.Cmd) (svc.Status, error) {
	if cmd != svc.Stop {
		return svc.Status{}, errIdentity
	}
	s.stops++
	s.state = svc.Stopped
	return s.Query()
}
func (s *fakeRegisteredService) UpdateConfig(cfg mgr.Config) error {
	s.updates++
	s.conf = cfg
	if s.updates <= s.failUpdate {
		return windows.ERROR_ACCESS_DENIED
	}
	return nil
}
func (s *fakeRegisteredService) Start(...string) error {
	s.starts++
	if s.starts <= s.failStart {
		return windows.ERROR_ACCESS_DENIED
	}
	s.state = svc.Running
	return nil
}
func (s *fakeRegisteredService) Delete() error { s.deletes++; return nil }

func TestServiceRepairAndRecovery(t *testing.T) {
	const previousOwner = "S-1-5-21-123-456-789-1002"
	old := mgr.Config{BinaryPathName: syscall.EscapeArg(testService) + " serve " + previousOwner, ServiceType: windows.SERVICE_WIN32_OWN_PROCESS, ServiceStartName: "LocalSystem", StartType: mgr.StartManual}
	next := mgr.Config{ServiceType: windows.SERVICE_WIN32_OWN_PROCESS, StartType: mgr.StartAutomatic}
	for _, action := range []string{"install", "repair", "stop", "uninstall"} {
		f := &fakeRegisteredService{conf: old, state: svc.Running}
		if err := manageExisting(f, action, testService, account, next); err != nil {
			t.Fatal(err)
		}
		switch action {
		case "stop", "uninstall":
			if f.stops != 1 || f.starts != 0 || f.updates != 0 || (f.deletes == 1) != (action == "uninstall") {
				t.Fatal(action, f)
			}
		default:
			if f.stops != 1 || f.starts != 1 || f.updates != 1 || f.deletes != 0 || f.state != svc.Running || f.conf.StartType != mgr.StartAutomatic ||
				f.conf.BinaryPathName != syscall.EscapeArg(testService)+" serve "+account {
				t.Fatal(action, f)
			}
		}
	}
	for _, initial := range []svc.State{svc.Running, svc.Stopped} {
		for _, problem := range []string{"partial", "start", "rollback"} {
			f := &fakeRegisteredService{conf: old, state: initial}
			switch problem {
			case "partial":
				f.failUpdate = 1
			case "start":
				f.failStart = 1
			case "rollback":
				f.failUpdate = 2
			}
			err := manageExisting(f, "repair", testService, account, next)
			if err == nil || f.updates != 2 || f.deletes != 0 {
				t.Fatal(problem, err, f)
			}
			if problem == "rollback" {
				if !errors.Is(err, errRollback) || ManagementExitCode(err) != 7 {
					t.Fatal("incomplete recovery hidden")
				}
			} else if f.state != initial || f.conf.BinaryPathName != old.BinaryPathName || f.conf.StartType != old.StartType || errors.Is(err, errRollback) {
				t.Fatal("lost old registration or state", err, f)
			}
		}
	}
	f := &fakeRegisteredService{conf: old, state: svc.Running}
	f.conf.ServiceStartName = "NotOurService"
	if manageExisting(f, "uninstall", testService, account, next) == nil || f.stops+f.starts+f.deletes+f.updates != 0 {
		t.Fatal("foreign registration modified")
	}
}

func TestServiceFailedRemovalRestartsPriorRegistration(t *testing.T) {
	conf := mgr.Config{ServiceType: windows.SERVICE_WIN32_OWN_PROCESS, ServiceStartName: "LocalSystem", StartType: mgr.StartAutomatic, BinaryPathName: syscall.EscapeArg(testService) + " serve " + account}
	for _, state := range []svc.State{svc.Running, svc.Stopped} {
		f := &fakeRegisteredService{conf: conf, state: state}
		err := manageExisting(&deleteFailure{f}, "uninstall", testService, account, conf)
		if !errors.Is(err, windows.ERROR_ACCESS_DENIED) || f.state != state || f.updates != 0 {
			t.Fatal("failed deletion changed previous state", f, err)
		}
	}
}
