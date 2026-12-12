// Package winservice implements the optional Windows TUN device broker.
// It never loads user configuration, proxies, PACs, rules, plugins or scripts.
package winservice

import (
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

const (
	Name             = "ProcsTun"
	pipeName         = `\\.\pipe\Procs.Tun.Device.v1`
	serviceBinary    = "procs-service.exe"
	clientBinary     = "procs-core.exe"
	trustedInstaller = "S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464"
)

var errIdentity = errors.New("TUN 服务身份或安装位置不匹配")
var errUnsafe = errors.New("安装目录或程序文件允许非管理员修改，已拒绝启用 TUN 服务")

func trustedPrincipal(sid string) bool {
	return sid == "S-1-5-18" || sid == "S-1-5-32-544" || sid == trustedInstaller
}

func secureFile(path string) error {
	raw, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return err
	}
	attr, err := windows.GetFileAttributes(raw)
	if err != nil {
		return err
	}
	if attr&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
		return errUnsafe
	}
	sd, err := windows.GetNamedSecurityInfo(path, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION|windows.DACL_SECURITY_INFORMATION)
	if err != nil {
		return err
	}
	owner, _, err := sd.Owner()
	if err != nil || owner == nil || !trustedPrincipal(owner.String()) {
		return errUnsafe
	}
	acl, _, err := sd.DACL()
	if err != nil || acl == nil {
		return errUnsafe
	}
	const mutable = windows.WRITE_DAC | windows.WRITE_OWNER | windows.DELETE | windows.FILE_WRITE_DATA |
		windows.FILE_APPEND_DATA | windows.FILE_WRITE_ATTRIBUTES | windows.FILE_WRITE_EA |
		0x40 /* FILE_DELETE_CHILD */ | windows.GENERIC_ALL | windows.GENERIC_WRITE
	for i := uint32(0); i < uint32(acl.AceCount); i++ {
		var ace *windows.ACCESS_ALLOWED_ACE
		if err := windows.GetAce(acl, i, &ace); err != nil {
			return err
		}
		if ace.Header.AceFlags&windows.INHERIT_ONLY_ACE != 0 || ace.Header.AceType == windows.ACCESS_DENIED_ACE_TYPE {
			continue
		}
		if ace.Header.AceType != windows.ACCESS_ALLOWED_ACE_TYPE {
			return errUnsafe
		}
		if ace.Mask&mutable != 0 {
			principal := (*windows.SID)(unsafe.Pointer(&ace.SidStart))
			if !trustedPrincipal(principal.String()) {
				return errUnsafe
			}
		}
	}
	return nil
}

func trustedDirectory(expected string) (string, error) {
	base, err := windows.KnownFolderPath(windows.FOLDERID_ProgramFilesX64, 0)
	if err != nil {
		return "", err
	}
	dir := filepath.Join(base, "Procs")
	actual, err := os.Executable()
	if err != nil || !strings.EqualFold(filepath.Clean(actual), filepath.Join(dir, expected)) {
		return "", errIdentity
	}
	for _, path := range []string{dir, filepath.Join(dir, serviceBinary), filepath.Join(dir, clientBinary)} {
		if err := secureFile(path); err != nil {
			return "", err
		}
	}
	return dir, nil
}

func tokenOwner(t windows.Token) (string, error) {
	user, err := t.GetTokenUser()
	if err != nil {
		return "", err
	}
	return user.User.Sid.String(), nil
}

func userSID(s string) bool {
	sid, err := windows.StringToSid(s)
	return err == nil && sid.String() == s && (strings.HasPrefix(s, "S-1-5-21-") || strings.HasPrefix(s, "S-1-12-1-"))
}

func pipeACL(owner string) (string, error) {
	if !userSID(owner) {
		return "", errors.New("请使用安装账户重新安装 Procs TUN 服务")
	}
	// 0x12019b grants file read/write except FILE_CREATE_PIPE_INSTANCE.
	return "D:P(D;;GA;;;NU)(A;;GA;;;SY)(A;;0x12019b;;;" + owner + ")", nil
}

func pipeHandle(c net.Conn) (windows.Handle, error) {
	f, ok := c.(interface{ Fd() uintptr })
	if !ok {
		return 0, errIdentity
	}
	return windows.Handle(f.Fd()), nil
}

func verifyClient(c net.Conn, owner, dir string) error {
	h, err := pipeHandle(c)
	if err != nil {
		return err
	}
	var pid uint32
	if err := windows.GetNamedPipeClientProcessId(h, &pid); err != nil {
		return err
	}
	proc, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(proc)
	var token windows.Token
	if err := windows.OpenProcessToken(proc, windows.TOKEN_QUERY, &token); err != nil {
		return err
	}
	defer token.Close()
	sid, err := tokenOwner(token)
	if err != nil || sid != owner {
		return errIdentity
	}
	path := make([]uint16, 32768)
	n := uint32(len(path))
	if err := windows.QueryFullProcessImageName(proc, 0, &path[0], &n); err != nil {
		return err
	}
	want := filepath.Join(dir, clientBinary)
	if !strings.EqualFold(windows.UTF16ToString(path[:n]), want) {
		return errIdentity
	}
	if err := secureFile(dir); err != nil {
		return err
	}
	return secureFile(want)
}

// Query-only SCM rights suffice for a non-elevated desktop process.
func ServicePID() (uint32, error) {
	scm, err := windows.OpenSCManager(nil, nil, windows.SC_MANAGER_CONNECT)
	if err != nil {
		return 0, err
	}
	defer windows.CloseServiceHandle(scm)
	name, _ := windows.UTF16PtrFromString(Name)
	h, err := windows.OpenService(scm, name, windows.SERVICE_QUERY_STATUS)
	if err != nil {
		return 0, err
	}
	service := mgr.Service{Handle: h, Name: Name}
	defer service.Close()
	status, err := service.Query()
	if err != nil {
		return 0, err
	}
	if status.State != svc.Running || status.ProcessId == 0 {
		return 0, fmt.Errorf("%s 服务未运行", Name)
	}
	return status.ProcessId, nil
}

func verifyServer(c net.Conn) error {
	h, err := pipeHandle(c)
	if err != nil {
		return err
	}
	var pid uint32
	if err := windows.GetNamedPipeServerProcessId(h, &pid); err != nil {
		return err
	}
	want, err := ServicePID()
	if err != nil || pid != want {
		return errIdentity
	}
	return nil
}
