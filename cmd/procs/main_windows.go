package main

import (
	"fmt"

	"github.com/mintfog/sniffy/procs/engine"
	"golang.org/x/sys/windows"
	"io"
	"os"
	"path/filepath"
)

func main() {

	name, _ := windows.UTF16PtrFromString(`Local\Procs-Desktop-Engine-v1`)
	h, err := windows.CreateMutex(nil, false, name)
	if err != nil {
		fmt.Fprintln(os.Stderr, "Procs 已在运行")
		return
	}
	defer windows.CloseHandle(h)
	home, err := os.UserConfigDir()
	if err != nil {
		panic(err)
	}
	core, err := engine.New(filepath.Clean(home))
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return
	}
	defer core.Close()
	fmt.Println("PROCS " + core.Endpoint())
	_, _ = io.Copy(io.Discard, os.Stdin)
}
