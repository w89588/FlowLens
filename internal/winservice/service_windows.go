package winservice

import (
	"context"
	"errors"
	"fmt"
	"net"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	tun "github.com/metacubex/sing-tun"
	winio "github.com/tailscale/go-winio"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

type broker struct {
	dir   string
	owner string
}

func (b broker) serve(ctx context.Context, l net.Listener) error {
	// Only one active network entry can own the virtual adapter.
	for {
		c, err := l.Accept()
		if err != nil {
			return err
		}
		if ctx.Err() != nil {
			c.Close()
			return nil
		}
		if err := verifyClient(c, b.owner, b.dir); err != nil {
			c.Close()
			continue
		}
		cancel := context.AfterFunc(ctx, func() { c.Close() })
		handleDevice(c, func(opts tun.Options) (tun.Tun, error) {
			if ctx.Err() != nil {
				return nil, ctx.Err()
			}
			return tun.New(opts)
		})
		cancel()
	}
}

func (b broker) Execute(_ []string, requests <-chan svc.ChangeRequest, changes chan<- svc.Status) (bool, uint32) {
	changes <- svc.Status{State: svc.StartPending}
	acl, err := pipeACL(b.owner)
	if err != nil {
		return true, 1
	}
	listener, err := winio.ListenPipe(pipeName, &winio.PipeConfig{SecurityDescriptor: acl, InputBufferSize: 256 << 10, OutputBufferSize: 256 << 10})
	if err != nil {
		return true, 2
	}
	defer listener.Close()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan error, 1)
	go func() { done <- b.serve(ctx, listener) }()
	active := svc.Status{State: svc.Running, Accepts: svc.AcceptStop | svc.AcceptShutdown}
	changes <- active
	for {
		select {
		case <-done:
			return true, 3
		case req, ok := <-requests:
			if !ok || req.Cmd == svc.Stop || req.Cmd == svc.Shutdown {
				changes <- svc.Status{State: svc.StopPending, WaitHint: 15000}
				cancel()
				listener.Close()
				<-done
				return false, 0
			}
			if req.Cmd == svc.Interrogate {
				changes <- active
			}
		}
	}
}

func Run(owner string) error {
	isService, err := svc.IsWindowsService()
	if err != nil || !isService || !userSID(owner) {
		return errIdentity
	}
	who, err := tokenOwner(windows.GetCurrentProcessToken())
	if err != nil || who != "S-1-5-18" {
		return errIdentity
	}
	dir, err := trustedDirectory(serviceBinary)
	if err != nil {
		return err
	}
	// The driver is embedded by the pinned sing-tun Windows dependency.
	tun.TunnelType = "Meta"
	return svc.Run(Name, broker{dir: dir, owner: owner})
}

func isOurService(path, exe string) bool {
	i := strings.LastIndexByte(path, ' ')
	if i <= 0 || !strings.EqualFold(path[:i], syscall.EscapeArg(exe)+" serve") {
		return false
	}
	return userSID(path[i+1:])
}

type registeredService interface {
	Config() (mgr.Config, error)
	UpdateConfig(mgr.Config) error
	Query() (svc.Status, error)
	Control(svc.Cmd) (svc.Status, error)
	Start(...string) error
	Delete() error
}

func waitState(service registeredService, want svc.State) error {
	end := time.Now().Add(20 * time.Second)
	for time.Now().Before(end) {
		status, err := service.Query()
		if err != nil {
			return err
		}
		if status.State == want {
			return nil
		}
		if want == svc.Running && status.State == svc.Stopped {
			return fmt.Errorf("TUN 服务启动失败 (%d)", status.ServiceSpecificExitCode)
		}
		time.Sleep(150 * time.Millisecond)
	}
	return errTimeout
}

func stopService(service registeredService) error {
	state, err := service.Query()
	if err != nil {
		return err
	}
	if state.State == svc.Stopped {
		return nil
	}
	if state.State != svc.StopPending {
		_, err = service.Control(svc.Stop)
		if err != nil && !errors.Is(err, windows.ERROR_SERVICE_NOT_ACTIVE) {
			return err
		}
	}
	return waitState(service, svc.Stopped)
}

// Manage runs only in the protected elevated helper, never in the broker IPC.
func Manage(action string) error {
	if !validAction(action) && action != "stop" {
		return errIdentity
	}
	token := windows.GetCurrentProcessToken()
	if !token.IsElevated() {
		return errors.New("管理 FlowLens TUN 服务需要管理员权限")
	}
	dir, err := trustedDirectory(serviceBinary)
	if err != nil {
		return err
	}
	exe := filepath.Join(dir, serviceBinary)
	owner, err := tokenOwner(token)
	if err != nil {
		return err
	}
	if (action == "install" || action == "repair") && !userSID(owner) {
		return errors.New("请在交互 Windows 账户下安装")
	}
	m, err := mgr.Connect()
	if err != nil {
		return err
	}
	defer m.Disconnect()
	existing, err := m.OpenService(Name)
	created := errors.Is(err, windows.ERROR_SERVICE_DOES_NOT_EXIST)
	if err != nil && !created {
		return err
	}
	conf := serviceConfiguration()
	if !created {
		defer existing.Close()
		return manageExisting(existing, action, exe, owner, conf)
	}
	if action == "repair" {
		return errIdentity
	}
	if action != "install" {
		return nil
	}
	return createService(m, exe, owner, conf)
}

func serviceConfiguration() mgr.Config {
	return mgr.Config{DisplayName: "FlowLens TUN", Description: "仅为已授权的 FlowLens 内核打开本机虚拟网卡，断开后释放。", StartType: mgr.StartAutomatic, ServiceType: windows.SERVICE_WIN32_OWN_PROCESS, ErrorControl: mgr.ErrorNormal}
}

func createService(m *mgr.Mgr, exe, owner string, conf mgr.Config) error {
	existing, err := m.CreateService(Name, exe, conf, "serve", owner)
	if err != nil {
		return err
	}
	defer existing.Close()
	if err = startService(existing); err != nil {
		if existing.Delete() != nil {
			return errors.Join(errRollback, err)
		}
	}
	return err
}

func startService(service registeredService) error {
	if err := service.Start(); err != nil {
		return err
	}
	return waitState(service, svc.Running)
}

var errRollback = errors.New("操作失败，无法完全恢复原服务状态，请检查 Windows 服务或使用安装程序修复")

func manageExisting(service registeredService, action, exe, owner string, conf mgr.Config) error {
	old, err := service.Config()
	if err != nil {
		return err
	}
	if !validRegistration(old, exe) || (!validAction(action) && action != "stop") {
		return errIdentity
	}
	if (action == "install" || action == "repair") && !userSID(owner) {
		return errIdentity
	}
	state, err := service.Query()
	if err != nil {
		return err
	}
	if err = stopService(service); err != nil {
		return err
	}
	switch action {
	case "uninstall":
		if err = service.Delete(); err != nil && state.State == svc.Running {
			if restartErr := startService(service); restartErr != nil {
				return errors.Join(errRollback, err, restartErr)
			}
		}
		return err
	case "stop":
		return nil
	}
	// UpdateConfig can fail after changing only some SCM fields. Restore the
	// validated prior command and account even if the update itself failed.
	conf.BinaryPathName = syscall.EscapeArg(exe) + " serve " + owner
	if err = service.UpdateConfig(conf); err == nil {
		err = startService(service)
	}
	if err == nil {
		return nil
	}
	if stopService(service) != nil || service.UpdateConfig(old) != nil ||
		state.State == svc.Running && startService(service) != nil {
		return errors.Join(errRollback, err)
	}
	return err
}

func CheckAvailable() error {
	s := Inspect()
	if !s.Running || !s.Authorized {
		return errors.New(s.Message)
	}
	return nil
}
