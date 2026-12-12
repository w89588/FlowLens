package engine

import (
	"context"
	"debug/pe"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

// gh handles authentication itself. Never run 'auth token', copy credentials
// to a request, or include its stderr in an API error.
func readPrivateRelease(ctx context.Context, path, accept string, out io.Writer) error {
	binary, err := exec.LookPath("gh.exe")
	if err != nil || !filepath.IsAbs(binary) {
		return errors.New("未找到 GitHub CLI，请安装并登录 gh 或使用发布页")
	}
	cmd := exec.CommandContext(ctx, binary, "api", "--hostname", "github.com", "--method", "GET", "--header", "Accept: "+accept, path)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: windows.CREATE_NO_WINDOW}
	cmd.Env = append(cmd.Environ(), "GH_PROMPT_DISABLED=1", "GH_NO_UPDATE_NOTIFIER=1", "GH_NO_EXTENSION_UPDATE_NOTIFIER=1", "NO_COLOR=1")
	cmd.Stdout, cmd.Stderr = out, io.Discard
	if err = cmd.Run(); err != nil {
		return errors.New("GitHub CLI 读取发布失败，请确认已登录、有仓库权限且存在正式发布")
	}
	return nil
}

func verifyPlatformPackage(path string, f *os.File, _ int64) (bool, error) {
	// Inno Setup can use a 32-bit bootstrap executable for a 64-bit payload.
	binary, err := pe.NewFile(f)
	if err != nil || binary.Characteristics&pe.IMAGE_FILE_EXECUTABLE_IMAGE == 0 || binary.Characteristics&pe.IMAGE_FILE_DLL != 0 || (binary.Machine != pe.IMAGE_FILE_MACHINE_AMD64 && binary.Machine != pe.IMAGE_FILE_MACHINE_I386) {
		return false, errors.New("下载文件不符合 Windows 安装包格式")
	}
	var cert pe.DataDirectory
	switch h := binary.OptionalHeader.(type) {
	case *pe.OptionalHeader32:
		cert = h.DataDirectory[pe.IMAGE_DIRECTORY_ENTRY_SECURITY]
	case *pe.OptionalHeader64:
		cert = h.DataDirectory[pe.IMAGE_DIRECTORY_ENTRY_SECURITY]
	default:
		return false, errors.New("Windows 安装包缺少 PE 文件头")
	}
	filename, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return false, errors.New("安装包路径无效")
	}
	file := windows.WinTrustFileInfo{Size: uint32(unsafe.Sizeof(windows.WinTrustFileInfo{})), FilePath: filename}
	data := windows.WinTrustData{
		Size:                            uint32(unsafe.Sizeof(windows.WinTrustData{})),
		UIChoice:                        windows.WTD_UI_NONE,
		RevocationChecks:                windows.WTD_REVOKE_WHOLECHAIN,
		ProvFlags:                       windows.WTD_REVOCATION_CHECK_CHAIN_EXCLUDE_ROOT | windows.WTD_DISABLE_MD2_MD4,
		UnionChoice:                     windows.WTD_CHOICE_FILE,
		StateAction:                     windows.WTD_STATEACTION_VERIFY,
		FileOrCatalogOrBlobOrSgnrOrCert: unsafe.Pointer(&file),
	}
	verify := windows.WinVerifyTrustEx(windows.InvalidHWND, &windows.WINTRUST_ACTION_GENERIC_VERIFY_V2, &data)
	data.StateAction = windows.WTD_STATEACTION_CLOSE
	_ = windows.WinVerifyTrustEx(windows.InvalidHWND, &windows.WINTRUST_ACTION_GENERIC_VERIFY_V2, &data)
	if verify == nil {
		return true, nil
	}
	if cert.Size == 0 && cert.VirtualAddress == 0 && errors.Is(verify, syscall.Errno(windows.TRUST_E_NOSIGNATURE)) {
		return false, nil
	}
	return false, errors.New("Windows 未能验证安装包数字签名，已停止升级")
}

func markUpdateSource(path string) error {
	if err := os.WriteFile(path+":Zone.Identifier", []byte("[ZoneTransfer]\r\nZoneId=3\r\nHostUrl="+releasePage+"\r\n"), 0600); err != nil {
		return errors.New("无法记录安装包的网络来源，请从 GitHub 发布页手动下载")
	}
	return nil
}

func openAppUpdate(target string) error {
	filename, err := windows.UTF16PtrFromString(target)
	if err != nil || windows.ShellExecute(0, nil, filename, nil, nil, windows.SW_SHOWNORMAL) != nil {
		return errors.New("系统无法打开更新项目，请从 GitHub 发布页手动下载")
	}
	return nil
}
