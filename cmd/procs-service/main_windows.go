package main

import (
	"fmt"
	"github.com/mintfog/sniffy/procs/internal/winservice"
	"os"
)

func main() {
	var err error
	switch {
	case len(os.Args) == 2:
		err = winservice.Manage(os.Args[1])
	case len(os.Args) == 3 && os.Args[1] == "serve":
		err = winservice.Run(os.Args[2])
	default:
		err = fmt.Errorf("usage: procs-service.exe install | stop | uninstall")
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
