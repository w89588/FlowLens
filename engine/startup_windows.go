package engine

import (
	"errors"
	"os"
	"strings"

	"github.com/mintfog/sniffy/procs/internal/winservice"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const startupKey = `Software\Microsoft\Windows\CurrentVersion\Run`
const startupValue = "Procs"

func startupCommand() (string, error) {
	p, err := os.Executable()
	if err != nil {
		return "", err
	}
	exe, err := winservice.DesktopExecutable(p)
	if err != nil {
		return "", err
	}
	if info, statErr := os.Stat(exe); statErr != nil || !info.Mode().IsRegular() {
		return "", errors.New("未找到 Procs 主程序，请检查程序目录或修复安装")
	}
	return `"` + exe + `"`, nil
}

func startupEnabled() bool {
	expected, err := startupCommand()
	if err != nil {
		return false
	}
	k, err := registry.OpenKey(registry.CURRENT_USER, startupKey, registry.QUERY_VALUE)
	if err != nil {
		return false
	}
	defer k.Close()
	cmd, _, err := k.GetStringValue(startupValue)
	return err == nil && strings.EqualFold(cmd, expected)
}

func setStartup(enabled bool) error {
	cmd, err := startupCommand()
	if err != nil {
		return err
	}
	k, _, err := registry.CreateKey(registry.CURRENT_USER, startupKey, registry.QUERY_VALUE|registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	return updateStartupValue(k, cmd, enabled)
}

type startupStore interface {
	GetStringValue(string) (string, uint32, error)
	SetStringValue(string, string) error
	DeleteValue(string) error
}

func updateStartupValue(k startupStore, cmd string, enabled bool) error {
	old, _, err := k.GetStringValue(startupValue)
	if err != nil && !errors.Is(err, registry.ErrNotExist) {
		return err
	}
	if old != "" && !strings.EqualFold(old, cmd) {
		return errors.New("已存在其他位置的 Procs 登录启动项，请先在原安装中关闭")
	}
	if enabled {
		return k.SetStringValue(startupValue, cmd)
	}
	if old == "" {
		return nil
	}
	return k.DeleteValue(startupValue)
}

func checkTunAccess() error {
	if !windows.GetCurrentProcessToken().IsElevated() {
		return winservice.CheckAvailable()
	}
	return nil
}
