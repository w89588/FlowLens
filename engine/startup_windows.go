package engine

import (
	"errors"
	"os"
	"path/filepath"
	"strings"

	"github.com/mintfog/sniffy/flowlens/internal/winservice"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const startupKey = `Software\Microsoft\Windows\CurrentVersion\Run`
const startupValue = "FlowLens"
const oldStartupValue = "Procs"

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
	return loginCommand(exe), nil
}

// Flutter resolves Scoop's current junction before launching the core. Keep
// the stable path only when it refers to this installation, not a different
// version launched manually while an update is being installed.
func loginCommand(exe string) string {
	dir := filepath.Dir(exe)
	if app, _ := scoopApp(dir); app != "" {
		current := filepath.Join(app, "current")
		running, err := os.Stat(dir)
		active, currentErr := os.Stat(current)
		if err == nil && currentErr == nil && os.SameFile(running, active) {
			exe = filepath.Join(current, "FlowLens.exe")
		}
	}
	return `"` + exe + `"`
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
	cmd, kind, err := k.GetStringValue(startupValue)
	return err == nil && kind == registry.SZ && matchesLoginCommand(cmd, expected)
}

func (e *Engine) configureStartup(enabled bool) error {
	cmd, err := startupCommand()
	if err != nil {
		return err
	}
	k, _, err := registry.CreateKey(registry.CURRENT_USER, startupKey, registry.QUERY_VALUE|registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	return e.configureStartupValue(k, cmd, enabled)
}

// Enabling login startup opts into the usual network restore by default.
// A user who separately turned remembering off keeps that choice across
// future startup changes. Disabling login startup does not affect manual runs.
// The caller holds Engine.mu, so the snapshot matches the operation.
func (e *Engine) configureStartupValue(k startupStore, cmd string, enabled bool) error {
	p := e.resident.prefs
	if !enabled || p.Remember || p.RememberDisabled {
		return updateStartupValue(k, cmd, enabled)
	}
	before, err := ownedStartupValue(k, cmd)
	if err != nil {
		return err
	}
	if before != cmd {
		if err := k.SetStringValue(startupValue, cmd); err != nil {
			return err
		}
	}
	p.Remember = true
	err = e.storeResident(e.networkPrefs(p))
	if err == nil || before == cmd {
		return err
	}
	// Roll back only our own change. Another application may have edited the
	// value since the write, even though in-app changes are serialized.
	current, kind, readErr := k.GetStringValue(startupValue)
	if readErr != nil || kind != registry.SZ || current != cmd {
		return errors.Join(err, errors.New("启动项已变化或无法读取，请检查登录启动设置"))
	}
	var rollback error
	if before == "" {
		rollback = k.DeleteValue(startupValue)
	} else {
		rollback = k.SetStringValue(startupValue, before)
	}
	if rollback != nil {
		return errors.Join(err, errors.New("无法还原原登录启动项，请检查登录启动设置"), rollback)
	}
	return err
}

type startupStore interface {
	GetStringValue(string) (string, uint32, error)
	SetStringValue(string, string) error
	DeleteValue(string) error
}

// Earlier builds wrote a literal version. Only claim an exact, argument-free
// command for a Scoop-managed sibling of this app's current directory.
func matchesLoginCommand(value, cmd string) bool {
	if strings.EqualFold(value, cmd) {
		return true
	}
	if len(value) < 3 || len(cmd) < 3 {
		return false
	}
	current := filepath.Dir(cmd[1 : len(cmd)-1])
	if !strings.EqualFold(filepath.Base(current), "current") {
		return false
	}
	version := filepath.Base(filepath.Dir(value[1 : len(value)-1]))
	if !appVersionRE.MatchString(version) {
		return false
	}
	dir := filepath.Join(filepath.Dir(current), version)
	if !strings.EqualFold(value, `"`+filepath.Join(dir, "FlowLens.exe")+`"`) {
		return false
	}
	app, _ := scoopApp(current)
	if app == "" {
		return false
	}
	info, err := os.Lstat(dir)
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return false
	}
	previous, _ := scoopApp(dir)
	return previous == app
}

func matchesStartupValue(value, cmd string) bool {
	if matchesLoginCommand(value, cmd) {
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
	current, kind, err := k.GetStringValue(startupValue)
	if err != nil && !errors.Is(err, registry.ErrNotExist) {
		return err
	}
	if err == nil && (kind != registry.SZ || !matchesStartupValue(current, cmd)) {
		return nil
	}
	old, kind, oldErr := k.GetStringValue(oldStartupValue)
	ours := oldErr == nil && kind == registry.SZ && matchesStartupValue(old, cmd)
	if (current != "" || ours) && !strings.EqualFold(current, cmd) {
		if err := k.SetStringValue(startupValue, cmd); err != nil {
			return err
		}
	}
	if ours {
		return k.DeleteValue(oldStartupValue)
	}
	return nil
}

func ownedStartupValue(k startupStore, cmd string) (string, error) {
	old, kind, err := k.GetStringValue(startupValue)
	if errors.Is(err, registry.ErrNotExist) {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	if kind != registry.SZ || !matchesStartupValue(old, cmd) {
		return "", errors.New("已有登录启动项使用其他位置或参数，请先在原安装中关闭")
	}
	return old, nil
}

func updateStartupValue(k startupStore, cmd string, enabled bool) error {
	old, err := ownedStartupValue(k, cmd)
	if err != nil {
		return err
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
