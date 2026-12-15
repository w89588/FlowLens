//go:build linux && fnos

package main

import (
	"context"
	"errors"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"

	"github.com/mintfog/sniffy/flowlens/engine"
	"golang.org/x/sys/unix"
)

func main() {
	if err := run(); err != nil {
		log.Fatal(err)
	}
}

func run() error {
	home, target := os.Getenv("TRIM_PKGVAR"), os.Getenv("TRIM_APPDEST")
	if !filepath.IsAbs(home) || !filepath.IsAbs(target) {
		return errors.New("missing fnOS directories")
	}
	lock, err := os.Open(home)
	if err != nil {
		return err
	}
	defer lock.Close()
	if err = unix.Flock(int(lock.Fd()), unix.LOCK_EX|unix.LOCK_NB); err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer stop()
	core, err := engine.New(home)
	if err != nil {
		return err
	}
	defer core.Close()
	path := filepath.Join(target, "app.sock")
	if fi, err := os.Lstat(path); err == nil && fi.Mode()&os.ModeSocket != 0 {
		if err = os.Remove(path); err != nil {
			return err
		}
	}
	ln, err := net.Listen("unix", path)
	if err != nil {
		return err
	}
	defer ln.Close()
	// Only the package user and the privileged fnOS gateway may access this socket.
	if err = os.Chmod(path, 0600); err != nil {
		return err
	}
	srv := http.Server{
		Handler:     core.FnOS(filepath.Join(target, "web")),
		BaseContext: func(net.Listener) context.Context { return ctx },
		ReadTimeout: 30 * time.Second, ReadHeaderTimeout: 5 * time.Second, IdleTimeout: 60 * time.Second,
	}
	done := make(chan error, 1)
	go func() { done <- srv.Serve(ln) }()
	select {
	case err := <-done:
		return err
	case <-ctx.Done():
		timeout, cancel := context.WithTimeout(context.Background(), 8*time.Second)
		defer cancel()
		return srv.Shutdown(timeout)
	}
}
