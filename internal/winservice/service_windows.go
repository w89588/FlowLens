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

func waitState(service *mgr.Service, want svc.State) error {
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
	return errors.New("等待 Windows TUN 服务状态超时")
}

func stopService(service *mgr.Service) error {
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

// Manage is invoked by the elevated installer, never from the background IPC.
func Manage(action string) error {
	if action != "install" && action != "uninstall" && action != "stop" {
		return errIdentity
	}
	token := windows.GetCurrentProcessToken()
	if !token.IsElevated() {
		return errors.New("管理 Procs TUN 服务需要管理员权限")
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
	if action == "install" && !userSID(owner) {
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
	conf := mgr.Config{DisplayName: "Procs TUN", Description: "仅为已授权的 Procs 内核打开本机虚拟网卡，断开后释放。", StartType: mgr.StartAutomatic, ServiceType: windows.SERVICE_WIN32_OWN_PROCESS, ErrorControl: mgr.ErrorNormal}
	var old mgr.Config
	if created {
		if action != "install" {
			return nil
		}
		existing, err = m.CreateService(Name, exe, conf, "serve", owner)
		if err != nil {
			return err
		}
		defer existing.Close()
	} else {
		defer existing.Close()
		old, err = existing.Config()
		if err != nil {
			return err
		}
		if !isOurService(old.BinaryPathName, exe) || old.ServiceType != windows.SERVICE_WIN32_OWN_PROCESS || !strings.EqualFold(old.ServiceStartName, "LocalSystem") {
			return errIdentity
		}
		if err := stopService(existing); err != nil {
			return err
		}
		if action == "uninstall" {
			return existing.Delete()
		}
		if action == "stop" {
			return nil
		}
		conf.BinaryPathName = syscall.EscapeArg(exe) + " serve " + owner
		if err := existing.UpdateConfig(conf); err != nil {
			return err
		}
	}
	if err = existing.Start(); err == nil {
		err = waitState(existing, svc.Running)
	}
	if err != nil {
		if created {
			_ = existing.Delete()
		} else {
			_ = existing.UpdateConfig(old)
		}
	}
	return err
}

func CheckAvailable() error {
	if _, err := ServicePID(); err != nil {
		return errors.New("请通过安装包启用 Procs TUN 服务，或以管理员身份打开 Procs")
	}
	if _, err := trustedDirectory(clientBinary); err != nil {
		return errors.New("TUN 服务仅授权 Program Files 下完整安装的 Procs，请重新安装或以管理员身份运行")
	}
	return nil
}
