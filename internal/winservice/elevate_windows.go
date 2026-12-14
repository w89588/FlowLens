package winservice

import (
	"errors"
	"fmt"
	"path/filepath"
	"runtime"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

// SHELLEXECUTEINFOW uses pointer-sized handles and DWORD-sized flags.
type shellExecuteInfo struct {
	size, mask                        uint32
	hwnd                              windows.Handle
	verb, file, parameters, directory *uint16
	show                              int32
	instance                          windows.Handle
	idList                            uintptr
	class                             *uint16
	classKey                          windows.Handle
	hotKey                            uint32
	iconOrMonitor                     windows.Handle
	process                           windows.Handle
}

var shellExecuteEx = windows.NewLazySystemDLL("shell32.dll").NewProc("ShellExecuteExW")

const (
	seeMaskNoCloseProcess = 0x40
	seeMaskNoAsync        = 0x100
	seeMaskFlagNoUI       = 0x400
)

func elevationInfo(dir, action string) (*shellExecuteInfo, error) {
	if !validAction(action) || !filepath.IsAbs(dir) || filepath.Base(dir) != runtimeName {
		return nil, errIdentity
	}
	file, err := windows.UTF16PtrFromString(filepath.Join(dir, serviceBinary))
	if err != nil {
		return nil, err
	}
	cwd, err := windows.UTF16PtrFromString(dir)
	if err != nil {
		return nil, err
	}
	verb, _ := windows.UTF16PtrFromString("runas")
	parameters, _ := windows.UTF16PtrFromString(action)
	return &shellExecuteInfo{
		size: uint32(unsafe.Sizeof(shellExecuteInfo{})),
		mask: seeMaskNoCloseProcess | seeMaskNoAsync | seeMaskFlagNoUI,
		verb: verb, file: file, parameters: parameters, directory: cwd, show: windows.SW_HIDE,
	}, nil
}

func elevationError(err error) error {
	if errors.Is(err, windows.ERROR_CANCELLED) {
		return errors.New("已取消管理员授权，未执行 TUN 服务操作")
	}
	if errors.Is(err, windows.ERROR_TIMEOUT) || errors.Is(err, windows.WAIT_TIMEOUT) {
		return errTimeout
	}
	return errors.New("无法启动受保护的 TUN 服务管理程序，请检查安装和管理员权限")
}

func runElevated(dir, action string) error {
	trusted, err := runtimeDirectory()
	if err != nil || dir != trusted {
		return errIdentity
	}
	info, err := elevationInfo(dir, action)
	if err != nil {
		return err
	}
	if err = launchElevated(info); err != nil {
		return elevationError(err)
	}
	return awaitManagement(info.process)
}

func launchElevated(info *shellExecuteInfo) error {
	var err error
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	// S_FALSE also means a successful initialization and must be balanced.
	if err = windows.CoInitializeEx(0, windows.COINIT_APARTMENTTHREADED|windows.COINIT_DISABLE_OLE1DDE); err != nil && !errors.Is(err, syscall.Errno(1)) {
		return elevationError(err)
	}
	defer windows.CoUninitialize()
	if err = shellExecuteEx.Find(); err != nil {
		return elevationError(err)
	}
	ok, _, callErr := shellExecuteEx.Call(uintptr(unsafe.Pointer(info)))
	runtime.KeepAlive(info)
	if ok == 0 {
		return callErr
	}
	if info.process == 0 || info.process == windows.InvalidHandle {
		return errIdentity
	}
	return nil
}

func awaitManagement(process windows.Handle) error {
	defer windows.CloseHandle(process)
	// The API response has a separate deadline. Never drop the process handle
	// and unlock TUN while the elevated operation can still change the service.
	wait, err := windows.WaitForSingleObject(process, windows.INFINITE)
	if err != nil {
		return errors.New("等待 TUN 服务管理程序失败，请刷新检查")
	}
	if wait != windows.WAIT_OBJECT_0 {
		return errors.New("服务管理程序未正常返回，请刷新检查")
	}
	var code uint32
	if err = windows.GetExitCodeProcess(process, &code); err != nil {
		return errors.New("无法确认服务管理程序退出状态，请刷新检查")
	}
	return managementResult(code)
}

func managementResult(code uint32) error {
	switch code {
	case 0:
		return nil
	case 2:
		return errIdentity
	case 3:
		return errUnsafe
	case 4:
		return errDigest
	case 5:
		return errors.New("访问 Windows 服务管理器失败，请确认管理员权限")
	case 6:
		return errTimeout
	case 7:
		return errRollback
	default:
		return fmt.Errorf("TUN 服务操作失败（错误码 %d），请检查安装和服务状态", code)
	}
}

// ManagementExitCode transfers a small fixed set of failures to the
// unprivileged caller without exposing tokens, names or filesystem paths.
func ManagementExitCode(err error) int {
	switch {
	case err == nil:
		return 0
	case errors.Is(err, errRollback):
		return 7
	case errors.Is(err, errIdentity):
		return 2
	case errors.Is(err, errUnsafe):
		return 3
	case errors.Is(err, errDigest), errors.Is(err, errInstall):
		return 4
	case errors.Is(err, windows.ERROR_ACCESS_DENIED):
		return 5
	case errors.Is(err, errTimeout), errors.Is(err, windows.ERROR_SERVICE_REQUEST_TIMEOUT):
		return 6
	default:
		return 1
	}
}
