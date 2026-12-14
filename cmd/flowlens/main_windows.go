package main

import (
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/mintfog/sniffy/flowlens/engine"
	"golang.org/x/sys/windows"
)

func main() {
	// Also hold the previous lock to prevent concurrent migration and writes
	// by a desktop installed before 0.19.
	for _, mutex := range []string{`Local\FlowLens-Desktop-Engine-v1`, `Local\Procs-Desktop-Engine-v1`} {
		name, _ := windows.UTF16PtrFromString(mutex)
		h, err := windows.CreateMutex(nil, false, name)
		if err != nil {
			fmt.Fprintln(os.Stderr, "FlowLens 已在运行")
			return
		}
		defer windows.CloseHandle(h)
	}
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
	engine.MigrateLegacyStartup()
	core.StartReleaseChecks()
	fmt.Println("FLOWLENS " + core.Endpoint())
	_, _ = io.Copy(io.Discard, os.Stdin)
}
