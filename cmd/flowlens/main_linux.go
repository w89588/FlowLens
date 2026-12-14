//go:build !android && !ohos

package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"

	"github.com/mintfog/sniffy/flowlens/engine"
	"golang.org/x/sys/unix"
)

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run() error {
	home, err := os.UserConfigDir()
	if err != nil {
		return err
	}
	// Keep one owner for the configuration and session databases, even with
	// multiple graphical sessions. The kernel releases the lock on process exit.
	dir, err := engine.ConfigDirectory(home)
	if err != nil {
		return err
	}
	if err = os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	lock, err := os.Open(dir)
	if err != nil {
		return err
	}
	defer lock.Close()
	if err = unix.Flock(int(lock.Fd()), unix.LOCK_EX|unix.LOCK_NB); err != nil {
		if errors.Is(err, unix.EWOULDBLOCK) {
			return errors.New("FlowLens 已在运行")
		}
		return err
	}
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer signal.Stop(stop)
	core, err := engine.New(home)
	if err != nil {
		return err
	}
	defer core.Close()
	if _, err = fmt.Println("FLOWLENS " + core.Endpoint()); err != nil {
		return err
	}
	closed := make(chan struct{})
	go func() { _, _ = io.Copy(io.Discard, os.Stdin); close(closed) }()
	select {
	case <-closed:
	case <-stop:
	}
	return nil
}
