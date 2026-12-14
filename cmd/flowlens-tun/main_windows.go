// The portable UAC worker handles exactly one Wintun session, never a service.
package main

import (
	"github.com/mintfog/sniffy/flowlens/internal/winservice"
	"golang.org/x/sys/windows"
	"os"
)

func main() {
	if windows.SetDefaultDllDirectories(windows.LOAD_LIBRARY_SEARCH_SYSTEM32) != nil || winservice.RunPortable(os.Args[1:]) != nil {
		os.Exit(1)
	}
}
