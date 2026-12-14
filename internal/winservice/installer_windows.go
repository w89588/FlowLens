package winservice

import (
	"crypto/rand"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

// Inno stages these two inert-to-the-running-service files first. It never
// executes an old binary to repair a damaged installation. Only the fixed,
// protected maintenance copy can enter this installer-only code path.
const maintenanceBinary = "flowlens-maintenance.exe"
const corePayload = "flowlens-core.install"

func InstallerAction(action string) bool {
	return action == "deploy-on" || action == "deploy-off" || action == "remove-service"
}

func checkInstallTargets(dir string, check pathCheck) error {
	if err := checkRuntimeFiles(dir, nil, check); err != nil {
		return err
	}
	for _, name := range []string{maintenanceBinary, corePayload} {
		err := check(filepath.Join(dir, name), false, "")
		if err != nil && !errors.Is(err, windows.ERROR_FILE_NOT_FOUND) && !errors.Is(err, windows.ERROR_PATH_NOT_FOUND) {
			return err
		}
	}
	return nil
}

type installKey interface {
	GetStringValue(string) (string, uint32, error)
	SetStringValue(string, string) error
	DeleteValue(string) error
}
type installRecord struct{ dir, service, core string }

func readInstallRecord(k installKey, pending bool) (installRecord, error) {
	var r installRecord
	for field, out := range map[string]*string{"InstallDir": &r.dir, signingKey: &r.service, coreKey: &r.core} {
		if pending {
			field = "Pending" + field
		}
		v, kind, err := k.GetStringValue(field)
		if !pending && errors.Is(err, registry.ErrNotExist) {
			continue
		}
		if err != nil || kind != registry.SZ || v == "" {
			return r, errInstall
		}
		*out = v
	}
	if pending && (!validDigest(r.core) || !validDigest(r.service)) {
		return r, errDigest
	}
	return r, nil
}

func writeInstallRecord(k installKey, r installRecord) error {
	var failures error
	for field, value := range map[string]string{"InstallDir": r.dir, signingKey: r.service, coreKey: r.core} {
		var err error
		if value == "" {
			err = k.DeleteValue(field)
			if errors.Is(err, registry.ErrNotExist) {
				err = nil
			}
		} else {
			err = k.SetStringValue(field, value)
		}
		failures = errors.Join(failures, err)
	}
	return failures
}

// Everything in a swap stays on the protected volume. Prepare and verify
// before touching the running service. Do not follow a user-selected path.
type fileSwap struct {
	target, staged, backup string
	changed                bool
}

func stageBinary(dir, source, dest, digest string, check pathCheck) (fileSwap, error) {
	var swap fileSwap
	src := filepath.Join(dir, source)
	if !validDigest(digest) {
		return swap, errDigest
	}
	if err := check(src, false, digest); err != nil {
		return swap, err
	}
	in, err := os.Open(src)
	if err != nil {
		return swap, err
	}
	defer in.Close()
	out, err := os.CreateTemp(dir, ".flowlens-new-")
	if err != nil {
		return swap, err
	}
	_, err = io.Copy(out, in)
	if err == nil {
		err = out.Sync()
	}
	err = errors.Join(err, out.Close())
	if err == nil {
		err = check(out.Name(), false, digest)
	}
	if err != nil {
		_ = os.Remove(out.Name())
		return swap, err
	}
	return fileSwap{target: filepath.Join(dir, dest), staged: out.Name()}, nil
}

func (s *fileSwap) replace() error {
	backup := s.target + ".prior-" + rand.Text()
	if err := os.Rename(s.target, backup); err == nil {
		s.backup = backup
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if err := os.Rename(s.staged, s.target); err != nil {
		return err
	}
	s.changed = true
	s.staged = ""
	return nil
}
func (s *fileSwap) restore() error {
	if s.backup != "" {
		if err := os.Rename(s.backup, s.target); err != nil {
			return err
		}
		s.backup = ""
	} else if s.changed {
		if err := os.Remove(s.target); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	s.changed = false
	return nil
}
func (s *fileSwap) cleanup(committed bool) {
	if s.staged != "" {
		_ = os.Remove(s.staged)
	}
	// Keep the prior copy for manual recovery if rollback itself failed.
	if committed && s.backup != "" {
		_ = os.Remove(s.backup)
	}
}

type installChange struct {
	key           installKey
	before, after installRecord
	core, service fileSwap
	wroteKeys     bool
}

func (c *installChange) apply() error {
	if err := c.core.replace(); err != nil {
		return err
	}
	if err := c.service.replace(); err != nil {
		return err
	}
	c.wroteKeys = true
	return writeInstallRecord(c.key, c.after)
}
func (c *installChange) undo() error {
	var err error
	if c.wroteKeys {
		err = writeInstallRecord(c.key, c.before)
	}
	return errors.Join(err, c.service.restore(), c.core.restore())
}

func legacyExecutable(config mgr.Config, dir string) string {
	for _, folder := range []string{"Procs Runtime", "Procs"} {
		path := filepath.Join(filepath.Dir(dir), folder, legacyServiceBinary)
		if validRegistration(config, path) {
			return path
		}
	}
	return ""
}

type installerPlan struct {
	action, dir string
	existing    registeredService
	create      func() error
	// Non-nil only for the old SCM name, never for an arbitrary registration.
	replacement func(owner string) (registeredService, error)
	verifyOld   func(string) bool
	apply, undo func() error
}

func (p installerPlan) run() (err error) {
	if !InstallerAction(p.action) {
		return errIdentity
	}
	target := filepath.Join(p.dir, serviceBinary)
	prior := p.existing
	var old mgr.Config
	var oldExe string
	wasRunning, configChanged := false, false
	if prior != nil {
		old, err = prior.Config()
		if err != nil {
			return err
		}
		oldExe = target
		if p.replacement != nil {
			oldExe = legacyExecutable(old, p.dir)
			if oldExe == "" || p.action == "remove-service" {
				return errIdentity
			}
		} else if !validRegistration(old, oldExe) {
			return errIdentity
		}
		state, err := prior.Query()
		if err != nil {
			return err
		}
		if state.State != svc.Running && state.State != svc.Stopped {
			return errBusy
		}
		wasRunning = state.State == svc.Running
		if err = stopService(prior); err != nil {
			return err
		}
	}
	// SCM rollback and binary/registry rollback are a single operation. In
	// particular, never start a restored service until its old files verify.
	defer func() {
		if err == nil {
			return
		}
		var rollback error
		if configChanged {
			if stopErr := stopService(prior); stopErr != nil {
				err = errors.Join(errRollback, err, stopErr)
				return
			}
			rollback = prior.UpdateConfig(old)
		}
		if p.action != "remove-service" {
			rollback = errors.Join(rollback, p.undo())
		}
		if wasRunning && rollback == nil {
			if !p.verifyOld(oldExe) {
				rollback = errDigest
			} else {
				rollback = startService(prior)
			}
		}
		if rollback != nil {
			err = errors.Join(errRollback, err, rollback)
		}
	}()
	if p.action != "remove-service" {
		if err = p.apply(); err != nil {
			return err
		}
	}
	if p.action != "deploy-on" {
		if prior == nil {
			return nil
		}
		return prior.Delete()
	}
	if prior == nil {
		return p.create()
	}
	// An upgrade preserves the previous binding even if another administrator
	// approved the installer. Only explicit application repair rebinds the SID.
	next := old
	owner := old.BinaryPathName[strings.LastIndexByte(old.BinaryPathName, ' ')+1:]
	if p.replacement != nil {
		// SCM service names are immutable. Release the display name first,
		// but keep the stopped registration until its replacement is running.
		next.DisplayName = "FlowLens TUN (previous)"
		configChanged = true
		if err = prior.UpdateConfig(next); err != nil {
			return err
		}
		fresh, createErr := p.replacement(owner)
		if createErr != nil {
			return createErr
		}
		// Release the SCM handle before rolling back the old display name.
		if handle, ok := fresh.(io.Closer); ok {
			defer handle.Close()
		}
		if err = startService(fresh); err == nil {
			err = prior.Delete()
		}
		if err != nil {
			if stopErr := stopService(fresh); stopErr != nil {
				return errors.Join(errRollback, err, stopErr)
			}
			if deleteErr := fresh.Delete(); deleteErr != nil {
				return errors.Join(errRollback, err, deleteErr)
			}
		}
		return err
	}
	next.BinaryPathName = syscall.EscapeArg(target) + " serve " + owner
	defaults := serviceConfiguration()
	next.DisplayName, next.Description = defaults.DisplayName, defaults.Description
	next.StartType = defaults.StartType
	configChanged = true
	if err = prior.UpdateConfig(next); err != nil {
		return err
	}
	return startService(prior)
}

func Maintain(action string) error {
	if !InstallerAction(action) || !windows.GetCurrentProcessToken().IsElevated() {
		return errIdentity
	}
	dir, err := runtimeDirectory()
	if err != nil {
		return err
	}
	actual, err := os.Executable()
	if err != nil || !strings.EqualFold(actual, filepath.Join(dir, maintenanceBinary)) {
		return errIdentity
	}
	if err = checkInstallTargets(dir, checkPath); err != nil {
		return err
	}
	k, err := openInstallRecord(registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	c := installChange{key: k}
	c.before, err = readInstallRecord(k, false)
	if err != nil {
		return err
	}
	committed := false
	defer func() { c.core.cleanup(committed); c.service.cleanup(committed) }()
	if action == "remove-service" {
		if !validDigest(c.before.service) {
			return errDigest
		}
		if err = checkPath(actual, false, c.before.service); err != nil {
			return err
		}
	} else {
		c.after, err = readInstallRecord(k, true)
		if err != nil {
			return err
		}
		if _, err = desktopExecutable(filepath.Join(dir, clientBinary), dir, func() (string, error) { return c.after.dir, nil }); err != nil {
			return err
		}
		c.service, err = stageBinary(dir, maintenanceBinary, serviceBinary, c.after.service, checkPath)
		if err != nil {
			return err
		}
		c.core, err = stageBinary(dir, corePayload, clientBinary, c.after.core, checkPath)
		if err != nil {
			return err
		}
	}
	m, err := mgr.Connect()
	if err != nil {
		return err
	}
	defer m.Disconnect()
	plan := installerPlan{action: action, dir: dir, apply: c.apply, undo: c.undo}
	svcObj, err := m.OpenService(Name)
	if err == nil {
		defer svcObj.Close()
		if !validDigest(c.before.service) {
			return errInstall
		}
		plan.existing = svcObj
	} else if !errors.Is(err, windows.ERROR_SERVICE_DOES_NOT_EXIST) {
		return err
	}
	previous := c.before
	oldService, err := m.OpenService(legacyServiceName)
	if err == nil {
		defer oldService.Close()
		if plan.existing != nil || action == "remove-service" {
			return errIdentity
		}
		oldKey, openErr := openNamedInstallRecord(legacyInstallationKey, 0)
		if openErr != nil {
			return openErr
		}
		defer oldKey.Close()
		previous, err = readInstallRecord(oldKey, false)
		if err != nil || !validDigest(previous.service) {
			return errInstall
		}
		plan.existing = oldService
		plan.replacement = func(owner string) (registeredService, error) {
			return m.CreateService(Name, filepath.Join(dir, serviceBinary), serviceConfiguration(), "serve", owner)
		}
	} else if !errors.Is(err, windows.ERROR_SERVICE_DOES_NOT_EXIST) {
		return err
	}
	plan.verifyOld = func(exe string) bool {
		if checkPath(filepath.Dir(exe), true, "") != nil || checkPath(exe, false, previous.service) != nil {
			return false
		}
		if strings.EqualFold(filepath.Dir(exe), dir) {
			return checkRuntimeIntegrity(dir) == nil
		}
		return checkPath(filepath.Join(filepath.Dir(exe), legacyClientBinary), false, previous.core) == nil
	}
	plan.create = func() error {
		owner, err := tokenOwner(windows.GetCurrentProcessToken())
		if err != nil || !userSID(owner) {
			return errIdentity
		}
		return createService(m, filepath.Join(dir, serviceBinary), owner, serviceConfiguration())
	}
	err = plan.run()
	committed = err == nil
	return err
}
