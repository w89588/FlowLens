package engine

import (
	"slices"
	"strings"
	"unsafe"

	"golang.org/x/sys/windows"
)

// Process names are fetched on demand for a local picker. Do not read command
// lines, process environments, user names or executable locations.
func runningProcessNames() []string {
	names := []string{}
	snap, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return names
	}
	defer windows.CloseHandle(snap)
	var p windows.ProcessEntry32
	p.Size = uint32(unsafe.Sizeof(p))
	seen := map[string]bool{}
	for err = windows.Process32First(snap, &p); err == nil; err = windows.Process32Next(snap, &p) {
		name := windows.UTF16ToString(p.ExeFile[:])
		key := strings.ToLower(name)
		if name != "" && !seen[key] && p.ProcessID > 0 {
			names = append(names, name)
			seen[key] = true
		}
	}
	slices.Sort(names)
	return names
}
