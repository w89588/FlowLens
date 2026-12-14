package winservice

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const runtimeName = "FlowLens Runtime"
const installationKey = `Software\FlowLens`

// Only the verified installer can open the previous registration for migration.
const legacyInstallationKey = `Software\Procs`
const legacyServiceName = "ProcsTun"
const legacyServiceBinary = "procs-service.exe"
const legacyClientBinary = "procs-core.exe"
const signingKey = "TunServiceSHA256"
const coreKey = "CoreSHA256"

var errDigest = errors.New("运行文件与安装记录不符，请使用安装程序修复 FlowLens")
var errInstall = errors.New("无法读取可信的 FlowLens 安装记录，请使用安装程序修复")
var errPortable = errors.New("便携版按需申请管理员权限。请从网络入口开启 TUN，关闭后自动释放虚拟网卡，无需安装系统服务。")

func runtimeDirectory() (string, error) {
	base, err := windows.KnownFolderPath(windows.FOLDERID_ProgramFilesX64, 0)
	if err != nil || !filepath.IsAbs(base) {
		return "", errInstall
	}
	return filepath.Join(base, runtimeName), nil
}

// The UI directory is user-selectable. It is used only for the unprivileged
// current user's login item, never for an elevated process or its working dir.
func DesktopExecutable(core string) (string, error) {
	dir, err := runtimeDirectory()
	if err != nil {
		return "", err
	}
	return desktopExecutable(core, dir, func() (string, error) {
		k, err := openInstallation()
		if err != nil {
			return "", err
		}
		defer k.Close()
		return installationValue(k, "InstallDir")
	})
}

func desktopExecutable(core, runtimeDir string, read func() (string, error)) (string, error) {
	if !strings.EqualFold(filepath.Clean(core), filepath.Join(runtimeDir, clientBinary)) {
		return filepath.Join(filepath.Dir(core), "FlowLens.exe"), nil
	}
	dir, err := read()
	if err != nil {
		return "", err
	}
	// Only a local absolute path is valid. Do not follow a UNC path, accept
	// extra command arguments, or fall back to the service directory.
	if !filepath.IsAbs(dir) || len(filepath.VolumeName(dir)) != 2 ||
		strings.ContainsAny(dir[2:], "\"\r\n\x00:") || filepath.Clean(dir) != dir ||
		strings.EqualFold(dir, runtimeDir) ||
		len(dir) > len(runtimeDir) && strings.EqualFold(dir[:len(runtimeDir)+1], runtimeDir+`\`) {
		return "", errInstall
	}
	return filepath.Join(dir, "FlowLens.exe"), nil
}

func openInstallation() (registry.Key, error) { return openInstallRecord(0) }

func openInstallRecord(extra uint32) (registry.Key, error) {
	return openNamedInstallRecord(installationKey, extra)
}

func openNamedInstallRecord(name string, extra uint32) (registry.Key, error) {
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, name, registry.READ|registry.WOW64_64KEY|extra)
	if err != nil {
		return 0, errInstall
	}
	// Refuse an installation record writable by unprivileged principals.
	sd, err := windows.GetSecurityInfo(windows.Handle(k), windows.SE_REGISTRY_KEY, windows.OWNER_SECURITY_INFORMATION|windows.DACL_SECURITY_INFORMATION)
	if err != nil || secureACL(sd, registry.SET_VALUE|registry.CREATE_SUB_KEY|registry.CREATE_LINK) != nil {
		k.Close()
		return 0, errInstall
	}
	return k, nil
}

func installationValue(k registry.Key, name string) (string, error) {
	value, kind, err := k.GetStringValue(name)
	if err != nil || kind != registry.SZ || value == "" {
		return "", errInstall
	}
	return value, nil
}

type runtimeDigests struct{ service, core string }

func readDigests() (runtimeDigests, error) {
	k, err := openInstallation()
	if err != nil {
		return runtimeDigests{}, err
	}
	defer k.Close()
	service, err := installationValue(k, signingKey)
	if err != nil {
		return runtimeDigests{}, err
	}
	core, err := installationValue(k, coreKey)
	if err != nil {
		return runtimeDigests{}, err
	}
	return runtimeDigests{service, core}, nil
}

func validDigest(s string) bool {
	if len(s) != sha256.Size*2 {
		return false
	}
	_, err := hex.DecodeString(s)
	return err == nil
}

func checkDigest(src io.Reader, expected string) error {
	if !validDigest(expected) {
		return errDigest
	}
	h := sha256.New()
	if _, err := io.Copy(h, src); err != nil {
		return err
	}
	if !strings.EqualFold(hex.EncodeToString(h.Sum(nil)), expected) {
		return errDigest
	}
	return nil
}

func validAttributes(attrs, links uint32, dir bool) bool {
	return attrs&windows.FILE_ATTRIBUTE_REPARSE_POINT == 0 &&
		(attrs&windows.FILE_ATTRIBUTE_DIRECTORY != 0) == dir && (dir || links == 1)
}

// Read attributes, owner, permissions and bytes from the very same handle.
// Never follow a junction or a file symlink, even during installer preflight.
func checkPath(path string, dir bool, digest string) error {
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return err
	}
	access := uint32(windows.FILE_READ_ATTRIBUTES | windows.READ_CONTROL)
	share := uint32(windows.FILE_SHARE_READ)
	if dir {
		share |= windows.FILE_SHARE_WRITE | windows.FILE_SHARE_DELETE
	}
	if digest != "" {
		access |= windows.GENERIC_READ
	}
	handle, err := windows.CreateFile(name, access, share, nil, windows.OPEN_EXISTING, windows.FILE_FLAG_BACKUP_SEMANTICS|windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)
	if err != nil {
		return err
	}
	f := os.NewFile(uintptr(handle), path)
	defer f.Close()
	var info windows.ByHandleFileInformation
	if err := windows.GetFileInformationByHandle(handle, &info); err != nil {
		return err
	}
	if !validAttributes(info.FileAttributes, info.NumberOfLinks, dir) {
		return errUnsafe
	}
	sd, err := windows.GetSecurityInfo(handle, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION|windows.DACL_SECURITY_INFORMATION)
	if err != nil {
		return err
	}
	const mutable = windows.FILE_WRITE_DATA | windows.FILE_APPEND_DATA | windows.FILE_WRITE_ATTRIBUTES | windows.FILE_WRITE_EA | 0x40 // FILE_DELETE_CHILD
	if err = secureACL(sd, mutable); err != nil {
		return err
	}
	if digest != "" {
		return checkDigest(f, digest)
	}
	return nil
}

type pathCheck func(string, bool, string) error

func checkRuntimeFiles(dir string, d *runtimeDigests, check pathCheck) error {
	// The parent must already exist and be protected before creating any
	// child. Missing runtime components are allowed only during preflight.
	if err := check(filepath.Dir(dir), true, ""); err != nil {
		return err
	}
	preflight := d == nil
	if preflight {
		d = &runtimeDigests{}
	} else if !validDigest(d.service) || !validDigest(d.core) {
		return errDigest
	}
	if err := check(dir, true, ""); err != nil {
		if preflight && errors.Is(err, windows.ERROR_FILE_NOT_FOUND) {
			return nil
		}
		return err
	}
	for _, item := range []struct{ name, digest string }{{serviceBinary, d.service}, {clientBinary, d.core}} {
		if err := check(filepath.Join(dir, item.name), false, item.digest); err != nil {
			if preflight && errors.Is(err, windows.ERROR_FILE_NOT_FOUND) {
				continue
			}
			return err
		}
	}
	return nil
}

// CheckRuntime is the installer's read-only preflight. The installer may
// execute this branch from its staging directory. No path arguments, service
// operations, registry writes or executable launches are accepted here.
func CheckRuntime() error {
	dir, err := runtimeDirectory()
	if err != nil {
		return err
	}
	if err = checkInstallTargets(dir, checkPath); err != nil {
		return err
	}
	// Reject an unrelated registration before any desktop files are staged.
	// This preview grants no authority. Maintain repeats the checks on the
	// same SCM handle that performs the transition.
	reg, err := queryRegistration()
	if err != nil {
		return err
	}
	previous, err := queryNamedRegistration(legacyServiceName)
	if err != nil {
		return err
	}
	if !reg.exists && !previous.exists {
		return nil
	}
	key := installationKey
	if previous.exists {
		if reg.exists || legacyExecutable(previous.config, dir) == "" {
			return errIdentity
		}
		key = legacyInstallationKey
	} else if !validRegistration(reg.config, filepath.Join(dir, serviceBinary)) {
		return errIdentity
	}
	k, err := openNamedInstallRecord(key, 0)
	if err != nil {
		return err
	}
	defer k.Close()
	digest, err := installationValue(k, signingKey)
	if err != nil || !validDigest(digest) {
		return errInstall
	}
	return nil
}

func checkRuntimeIntegrity(dir string) error {
	digests, err := readDigests()
	if err != nil {
		return err
	}
	return checkRuntimeFiles(dir, &digests, checkPath)
}

func validCaller(actual, dir, expected string) bool {
	return (expected == serviceBinary || expected == clientBinary) && strings.EqualFold(actual, filepath.Join(dir, expected))
}

func trustedDirectory(expected string) (string, error) {
	dir, err := runtimeDirectory()
	if err != nil {
		return "", err
	}
	actual, err := os.Executable()
	if err != nil || !validCaller(actual, dir, expected) {
		if expected == clientBinary {
			return "", errPortable
		}
		return "", errIdentity
	}
	if err = checkRuntimeIntegrity(dir); err != nil {
		return "", err
	}
	return dir, nil
}
