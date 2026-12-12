//go:build android

package mobile

import (
	"errors"
	"github.com/mintfog/sniffy/procs/engine"
	"sync"
	"syscall"
)

type Owner interface {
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
		c, err := engine.New(base)
		if err != nil {
			return "", err
		}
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
