package winservice

import (
	"errors"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

// Status is intended for local settings only. Never expose the installed
// account, full executable paths or registry contents to paired devices.
type Status struct {
	Installed  bool   `json:"installed"`
	Manageable bool   `json:"manageable"`
	Running    bool   `json:"running"`
	Authorized bool   `json:"authorized"`
	Message    string `json:"message"`
}

type registration struct {
	exists bool
	config mgr.Config
	status svc.Status
}

// Query-only SCM rights suffice for a non-elevated desktop process.
func queryRegistration() (registration, error) {
	scm, err := windows.OpenSCManager(nil, nil, windows.SC_MANAGER_CONNECT)
	if err != nil {
		return registration{}, err
	}
	defer windows.CloseServiceHandle(scm)
	name, _ := windows.UTF16PtrFromString(Name)
	h, err := windows.OpenService(scm, name, windows.SERVICE_QUERY_STATUS|windows.SERVICE_QUERY_CONFIG)
	if errors.Is(err, windows.ERROR_SERVICE_DOES_NOT_EXIST) {
		return registration{}, nil
	}
	if err != nil {
		return registration{}, err
	}
	service := mgr.Service{Handle: h, Name: Name}
	defer service.Close()
	cfg, err := service.Config()
	if err != nil {
		return registration{}, err
	}
	status, err := service.Query()
	if err != nil {
		return registration{}, err
	}
	return registration{exists: true, config: cfg, status: status}, nil
}

func validRegistration(conf mgr.Config, exe string) bool {
	return isOurService(conf.BinaryPathName, exe) && conf.ServiceType == windows.SERVICE_WIN32_OWN_PROCESS &&
		strings.EqualFold(conf.ServiceStartName, "LocalSystem")
}

func registrationStatus(reg registration, dir, owner string) Status {
	if !userSID(owner) {
		return Status{Message: "请在交互式 Windows 用户账户下管理服务。"}
	}
	if !reg.exists {
		return Status{Manageable: true, Message: "尚未安装 TUN 服务。安装时需要管理员授权。"}
	}
	if !validRegistration(reg.config, filepath.Join(dir, serviceBinary)) {
		return Status{Message: "发现名称相同但身份不匹配的服务，已拒绝管理。请先检查安装。"}
	}
	s := Status{Installed: true, Authorized: strings.HasSuffix(reg.config.BinaryPathName, " "+owner)}
	s.Running = reg.status.State == svc.Running && reg.status.ProcessId != 0
	s.Manageable = reg.status.State == svc.Stopped || s.Running || reg.status.State == svc.Paused
	switch {
	case !s.Manageable:
		s.Message = "TUN 服务状态正在变化，请稍后刷新。"
	case !s.Authorized:
		s.Message = "TUN 服务绑定了其他 Windows 账户，修复可重新绑定到执行授权的管理员账户。"
	case !s.Running:
		s.Message = "TUN 服务已停止，可通过修复重新启动。"
	case reg.config.StartType != mgr.StartAutomatic:
		s.Message = "TUN 服务正在运行，修复可恢复自动启动。"
	default:
		s.Message = "TUN 服务已运行，当前账户可直接使用。"
	}
	return s
}

func inspect() (string, Status) {
	dir, err := trustedDirectory(clientBinary)
	if err != nil {
		msg := "无法验证受保护的运行目录，请使用安装程序修复 Procs。"
		if errors.Is(err, errPortable) || errors.Is(err, errUnsafe) || errors.Is(err, errDigest) || errors.Is(err, errInstall) {
			msg = err.Error()
		}
		return "", Status{Message: msg}
	}
	owner, err := tokenOwner(windows.GetCurrentProcessToken())
	if err != nil {
		return "", Status{Message: "无法核对当前 Windows 账户。"}
	}
	reg, err := queryRegistration()
	if err != nil {
		return "", Status{Message: "无法读取 Windows 服务状态，请稍后刷新。"}
	}
	return dir, registrationStatus(reg, dir, owner)
}

// Inspect is a point-in-time snapshot, not permission to launch a future
// privileged action. Request rechecks the full installation on each call.
func Inspect() Status { _, s := inspect(); return s }

func ServicePID() (uint32, error) {
	dir, err := runtimeDirectory()
	if err != nil {
		return 0, err
	}
	owner, err := tokenOwner(windows.GetCurrentProcessToken())
	if err != nil {
		return 0, err
	}
	reg, err := queryRegistration()
	if err != nil {
		return 0, err
	}
	s := registrationStatus(reg, dir, owner)
	if !s.Running || !s.Authorized {
		return 0, errIdentity
	}
	return reg.status.ProcessId, nil
}

func validAction(action string) bool {
	return action == "install" || action == "repair" || action == "uninstall"
}

var requestMu sync.Mutex
var errBusy = errors.New("已有 TUN 服务操作正在进行，请稍后刷新")
var errTimeout = errors.New("等待管理员授权或服务操作超时，操作可能仍在进行，请稍后刷新")

// Request is the only entry point for a desktop-initiated privileged action.
// Never pass caller paths, SIDs, environment options or arbitrary arguments.
func Request(action string) error {
	if !validAction(action) {
		return errors.New("不支持的 TUN 服务操作")
	}
	if !requestMu.TryLock() {
		return errBusy
	}
	// ShellExecuteEx can wait for the user's UAC response synchronously.
	// Keep the gate until it actually returns, even after a caller timeout.
	done := make(chan error, 1)
	go func() {
		defer requestMu.Unlock()
		done <- requestService(action, inspect, runElevated)
	}()
	timer := time.NewTimer(100 * time.Second)
	defer timer.Stop()
	select {
	case err := <-done:
		return err
	case <-timer.C:
		return errTimeout
	}
}

func requestService(action string, check func() (string, Status), launch func(string, string) error) error {
	if !validAction(action) {
		return errIdentity
	}
	dir, s := check()
	if !s.Manageable || dir == "" {
		return errors.New(s.Message)
	}
	if action == "uninstall" && !s.Installed {
		return nil
	}
	if action == "repair" && !s.Installed {
		return errors.New("未找到需要修复的 TUN 服务，请刷新后重新检查")
	}
	if action == "install" && s.Installed {
		return errors.New("已安装 TUN 服务，请刷新后使用修复")
	}
	if err := launch(dir, action); err != nil {
		return err
	}
	after, next := check()
	if !strings.EqualFold(after, dir) || !next.Manageable {
		return errors.New("操作已返回，但无法确认服务状态，请刷新检查")
	}
	if action == "uninstall" {
		if next.Installed {
			return errors.New("服务仍在等待删除，请关闭其他服务管理窗口后刷新")
		}
		return nil
	}
	if !next.Installed || !next.Running || !next.Authorized {
		return errors.New(next.Message)
	}
	return nil
}
