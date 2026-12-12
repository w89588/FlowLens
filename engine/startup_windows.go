package engine

import (
	"errors"
	"os"
	"path/filepath"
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
		return "", errors.New("未找到 FlowLens 主程序，请检查程序目录或修复安装")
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

// Only migrate an exact legacy command in this installation. Other locations
// and commands with arguments may belong to a different portable installation.
func matchesStartupValue(value, cmd string) bool {
	if strings.EqualFold(value, cmd) {
		return true
	}
	if len(cmd) < 3 || cmd[0] != '"' || cmd[len(cmd)-1] != '"' {
		return false
	}
	dir, name := filepath.Split(cmd[1 : len(cmd)-1])
	return strings.EqualFold(name, "FlowLens.exe") && strings.EqualFold(value, "\""+dir+"procs.exe\"")
}

// MigrateLegacyStartup covers portable in-place upgrades and installations
// approved by a different administrator. Run only at desktop startup, never
// while polling status. Do not create a Run key or turn startup on.
func MigrateLegacyStartup() {
	cmd, err := startupCommand()
	if err != nil {
		return
	}
	k, err := registry.OpenKey(registry.CURRENT_USER, startupKey, registry.QUERY_VALUE|registry.SET_VALUE)
	if err != nil {
		return
	}
	defer k.Close()
	// The normal startup control remains available if migration fails.
	_ = migrateStartupValue(k, cmd)
}

func migrateStartupValue(k startupStore, cmd string) error {
	old, kind, err := k.GetStringValue(startupValue)
	if errors.Is(err, registry.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if kind != registry.SZ || strings.EqualFold(old, cmd) || !matchesStartupValue(old, cmd) {
		return nil
	}
	return k.SetStringValue(startupValue, cmd)
}

func updateStartupValue(k startupStore, cmd string, enabled bool) error {
	old, _, err := k.GetStringValue(startupValue)
	if err != nil && !errors.Is(err, registry.ErrNotExist) {
		return err
	}
	if old != "" && !matchesStartupValue(old, cmd) {
		return errors.New("已有登录启动项使用其他位置或参数，请先在原安装中关闭")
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
