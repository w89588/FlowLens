package winservice

import (
	"crypto/sha256"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const testRuntime = `C:\Program Files\FlowLens Runtime`
const testCore = testRuntime + `\flowlens-core.exe`
const testService = testRuntime + `\flowlens-service.exe`

// No HKLM/HKCU modifications, SCM calls or file permissions changes. Paths,
// installation values and security descriptors are synthetic.
func TestRuntimeLoginPaths(t *testing.T) {
	const desktop = `D:\自定义 安装\FlowLens`
	got, err := desktopExecutable(strings.ToLower(testCore), testRuntime, func() (string, error) { return desktop, nil })
	if err != nil || got != desktop+`\FlowLens.exe` {
		t.Fatal(got, err)
	}
	got, err = desktopExecutable(`D:\Portable\flowlens-core.exe`, testRuntime, func() (string, error) { t.Fatal("portable read registry"); return "", nil })
	if err != nil || got != `D:\Portable\FlowLens.exe` {
		t.Fatal(got, err)
	}
	for _, bad := range []string{"", `\bin`, `.\FlowLens`, `\\server\share`, `\\?\C:\UI`, `D:\test"\foo`, `D:\foo\..\bar`, `D:\foo:bar`, testRuntime, testRuntime + `\app`} {
		got, err = desktopExecutable(testCore, testRuntime, func() (string, error) { return bad, nil })
		if err == nil || got != "" {
			t.Errorf("bad UI path accepted %q", bad)
		}
	}
	got, err = desktopExecutable(testCore, testRuntime, func() (string, error) { return "", errInstall })
	if !errors.Is(err, errInstall) || got != "" {
		t.Fatal("fell back to runtime UI")
	}
}

func TestRuntimeCallerAndPathTypes(t *testing.T) {
	if !validCaller(testCore, testRuntime, clientBinary) || !validCaller(testService, testRuntime, serviceBinary) {
		t.Fatal("current installation rejected")
	}
	for _, path := range []string{`C:\Program Files\FlowLens\flowlens-core.exe`, `D:\user\FlowLens Runtime\flowlens-core.exe`, testService, testCore + ".bak", testRuntime + `\sub\..\flowlens-core.exe`} {
		if validCaller(path, testRuntime, clientBinary) {
			t.Errorf("bad caller %q", path)
		}
	}
	if validCaller(testRuntime+`\other.exe`, testRuntime, "other.exe") {
		t.Fatal("unknown runtime binary")
	}
	const dir = windows.FILE_ATTRIBUTE_DIRECTORY
	const link = windows.FILE_ATTRIBUTE_REPARSE_POINT
	if !validAttributes(dir, 2, true) || !validAttributes(0, 1, false) {
		t.Fatal("valid path rejected")
	}
	if validAttributes(dir, 1, false) || validAttributes(0, 1, true) || validAttributes(dir|link, 1, true) || validAttributes(link, 1, false) || validAttributes(0, 2, false) {
		t.Fatal("bad type, junction, symlink or hard link accepted")
	}
}

func TestRuntimeAccessControl(t *testing.T) {
	cases := []struct {
		sddl    string
		key, ok bool
	}{
		{"O:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;FRFX;;;BU)", false, true},
		{"O:SYD:P(A;;KA;;;BA)(A;;KR;;;BU)", true, true},
		{"O:BAD:P(A;;KA;;;BA)(A;;KW;;;BU)", true, false},
		{"O:BAD:P(A;;FA;;;BA)(A;;FW;;;AU)", false, false},
		{"O:BAD:P(A;;FA;;;BA)(A;;WD;;;BU)", false, false},
		{"O:BUD:P(A;;FR;;;BU)", false, false},
		{"O:BAD:NO_ACCESS_CONTROL", false, false},
	}
	for _, tc := range cases {
		sd, err := windows.SecurityDescriptorFromString(tc.sddl)
		if err != nil {
			t.Fatalf("%s %v", tc.sddl, err)
		}
		mask := windows.ACCESS_MASK(windows.FILE_WRITE_DATA | windows.FILE_WRITE_ATTRIBUTES)
		if tc.key {
			mask = registry.SET_VALUE | registry.CREATE_SUB_KEY | registry.CREATE_LINK
		}
		if got := secureACL(sd, mask) == nil; got != tc.ok {
			t.Errorf("ACL %q accepted=%t", tc.sddl, got)
		}
	}
}

func TestRuntimePreflightAndBothDigests(t *testing.T) {
	parent := filepath.Dir(testRuntime)
	expected := []string{parent, testRuntime, testService, testCore}
	hash := func(s string) string { return fmt.Sprintf("%X", sha256.Sum256([]byte(s))) }
	digests := runtimeDigests{hash("service"), hash("core")}
	files := map[string]string{testService: "service", testCore: "core"}
	var calls []string
	var failure string
	var problem error
	check := func(path string, dir bool, digest string) error {
		calls = append(calls, path)
		if failure == path {
			return problem
		}
		if dir != (path == parent || path == testRuntime) {
			t.Fatal("bad object type")
		}
		if digest != "" {
			return checkDigest(strings.NewReader(files[path]), digest)
		}
		return nil
	}
	if err := checkRuntimeFiles(testRuntime, &digests, check); err != nil || !slices.Equal(expected, calls) {
		t.Fatal(err, calls)
	}
	for _, path := range expected {
		failure = path
		for _, problem = range []error{errUnsafe, windows.ERROR_ACCESS_DENIED, windows.ERROR_FILE_NOT_FOUND} {
			if checkRuntimeFiles(testRuntime, &digests, check) == nil {
				t.Fatal("required object unavailable", path)
			}
			got := checkRuntimeFiles(testRuntime, nil, check)
			allow := path != parent && errors.Is(problem, windows.ERROR_FILE_NOT_FOUND)
			if (got == nil) != allow {
				t.Fatalf("preflight %s %v => %v", path, problem, got)
			}
		}
	}
	failure = testService
	problem = windows.ERROR_FILE_NOT_FOUND
	calls = nil
	if err := checkRuntimeFiles(testRuntime, nil, check); err != nil || !slices.Contains(calls, testCore) {
		t.Fatal("missing service bypassed next file check")
	}
	failure = ""
	for _, bad := range []runtimeDigests{{"a", digests.core}, {digests.service, ""}, {strings.Repeat("g", 64), digests.core}, {digests.core, digests.service}} {
		if !errors.Is(checkRuntimeFiles(testRuntime, &bad, check), errDigest) {
			t.Fatal("untrusted installation digest")
		}
	}
	for path, data := range files {
		files[path] = "tampered"
		if !errors.Is(checkRuntimeFiles(testRuntime, &digests, check), errDigest) {
			t.Fatal("failed to verify", path)
		}
		files[path] = data
	}
}
