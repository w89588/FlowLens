package main

import (
	"fmt"
	"os"

	"github.com/mintfog/sniffy/flowlens/internal/winservice"
)

func main() {
	var err error
	switch {
	case len(os.Args) == 2 && os.Args[1] == "check-runtime":
		err = winservice.CheckRuntime()
	case len(os.Args) == 2 && winservice.InstallerAction(os.Args[1]):
		err = winservice.Maintain(os.Args[1])
	case len(os.Args) == 2:
		err = winservice.Manage(os.Args[1])
	case len(os.Args) == 3 && os.Args[1] == "serve":
		err = winservice.Run(os.Args[2])
	default:
		err = fmt.Errorf("usage: flowlens-service.exe install | repair | stop | uninstall | check-runtime")
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(winservice.ManagementExitCode(err))
	}
}
