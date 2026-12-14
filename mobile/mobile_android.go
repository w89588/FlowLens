//go:build android

package mobile

import (
	"errors"
	"github.com/mintfog/sniffy/flowlens/engine"
	"sync"
	"syscall"
)

type Owner interface {
	LocalIPs(lanOnly bool) string
	Protect(data []byte, seal bool) ([]byte, error)
	Resolve(src, dst string, proto int32) string
}

var lock sync.Mutex
var core *engine.Engine

func Start(base string, owner Owner) (string, error) {
	lock.Lock()
	defer lock.Unlock()
	if core == nil {
		engine.SettingsCrypt = owner.Protect
		engine.SetResolver(owner.Resolve)
		engine.SetLocalIPs(owner.LocalIPs)
		c, err := engine.New(base)
		if err != nil {
			return "", err
		}
		c.StartReleaseChecks()
		core = c
	}
	return core.Endpoint(), nil
}
func Attach(fd int32) error {
	lock.Lock()
	defer lock.Unlock()
	if core == nil {
		syscall.Close(int(fd))
		return errors.New("内核未启动")
	}
	return core.Attach(int(fd))
}
func Detach() {
	lock.Lock()
	defer lock.Unlock()
	if core != nil {
		core.Detach()
	}
}

func TunSettings() (string, error) {
	lock.Lock()
	defer lock.Unlock()
	if core == nil {
		return "", errors.New("内核未启动")
	}
	return core.TunSettings()
}

// NetworkChanged is invoked only by Android's application-scoped callback.
// It refreshes the existing engine and cannot create the engine or a tunnel.
func NetworkChanged(kind string, online bool, servers string, revision int32, scene string) {
	lock.Lock()
	c := core
	lock.Unlock()
	if c != nil {
		c.UpdateUnderlay(kind, online, servers, revision, scene)
	}
}
