package engine

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"unsafe"

	"github.com/mintfog/sniffy/flowlens/internal/winservice"
	"golang.org/x/sys/windows"
)

// Only the current and pending locations live outside the selected directory.
// Switching is performed on cold start, before any databases or keys are opened.
type location struct {
	Current string `json:"current"`
	Pending string `json:"pending,omitempty"`
	Copy    bool   `json:"copy,omitempty"`
}

type desktopStorage struct {
	mu sync.Mutex
	location
	Default     string `json:"default"`
	Scoop       string `json:"scoop,omitempty"`
	Environment bool   `json:"environment"`
	Warning     string `json:"warning,omitempty"`
	pointer     string
	install     string
}

var errLocation = errors.New("请使用本地磁盘上的独立数据文件夹，不要选择磁盘根目录、程序目录、网络路径或链接")
var errOccupied = errors.New("目标目录已有文件。请另选空目录，或确认使用已有的 FlowLens 数据")
var errMissingData = errors.New("未找到原有 FlowLens 数据目录，请检查磁盘或设置 FLOWLENS_DATA_DIR 指向原目录")

func withinDirectory(root, path string) bool {
	if root == "" {
		return false
	}
	rel, err := filepath.Rel(root, path)
	return err == nil && (rel == "." || filepath.IsLocal(rel))
}

// The Scoop bucket extracts the binaries directly under apps/flowlens/<version>.
// Both per-user and global installations use the current junction for startup.
func scoopApp(version string) (app string, global bool) {
	app = filepath.Dir(version)
	apps := filepath.Dir(app)
	root := filepath.Dir(apps)
	if !strings.EqualFold(filepath.Base(app), "flowlens") || !strings.EqualFold(filepath.Base(apps), "apps") {
		return "", false
	}
	var install struct {
		Global bool `json:"global"`
	}
	b, err := os.ReadFile(filepath.Join(version, "scoop-install.json"))
	if errors.Is(err, fs.ErrNotExist) {
		b, err = os.ReadFile(filepath.Join(version, "install.json"))
	}
	if err != nil || json.Unmarshal(bytes.TrimPrefix(b, []byte{0xef, 0xbb, 0xbf}), &install) != nil {
		return "", false
	}
	return app, install.Global || withinDirectory(os.Getenv("ProgramData"), root) || withinDirectory(os.Getenv("SCOOP_GLOBAL"), root)
}

func scoopData(exe string) string {
	if !strings.EqualFold(filepath.Base(exe), "flowlens-core.exe") {
		return ""
	}
	app, global := scoopApp(filepath.Dir(exe))
	if app == "" || global {
		return ""
	}
	root := filepath.Dir(filepath.Dir(app))
	return filepath.Join(root, "persist", "flowlens", "userdata")
}

func dataPath(path string) (string, error) {
	if !filepath.IsAbs(path) || len(filepath.VolumeName(path)) != 2 || strings.ContainsAny(path[2:], "\x00\r\n:\"<>|?*") {
		return "", errLocation
	}
	path = filepath.Clean(path)
	if len(path) <= 3 || !filepath.IsLocal(path[3:]) {
		return "", errLocation
	}
	for _, part := range strings.Split(path[3:], "\\") {
		if strings.TrimRight(part, " .") != part {
			return "", errLocation
		}
	}
	root, _ := windows.UTF16PtrFromString(path[:3])
	if t := windows.GetDriveType(root); t != windows.DRIVE_FIXED && t != windows.DRIVE_REMOVABLE {
		return "", errLocation
	}
	for d := path; len(d) > 3; d = filepath.Dir(d) {
		info, err := os.Lstat(d)
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
			return "", errLocation
		}
	}
	return path, nil
}

func hasData(dir string) bool {
	for _, name := range []string{"routing.json", "resident.json", "geoip.metadb", "GeoIP.dat", "port.json", "certificates/sniffy-ca.crt"} {
		if info, err := os.Lstat(filepath.Join(dir, name)); err == nil && info.Mode().IsRegular() {
			return true
		}
	}
	return false
}

func emptyDirectory(path string) error {
	d, err := os.Open(path)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	defer d.Close()
	if _, err = d.Readdirnames(1); err == io.EOF {
		return nil
	}
	return errOccupied
}

// New directories may be outside the Windows profile (notably Scoop).
// Grant the current account, administrators and SYSTEM access at creation.
func privateDirectory(dir string) error {
	if st, err := os.Lstat(dir); err == nil {
		if !st.IsDir() || st.Mode()&os.ModeSymlink != 0 {
			return errLocation
		}
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(dir), 0700); err != nil {
		return err
	}
	user, err := windows.GetCurrentProcessToken().GetTokenUser()
	if err != nil {
		return err
	}
	sd, err := windows.SecurityDescriptorFromString("D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FA;;;" + user.User.Sid.String() + ")")
	if err != nil {
		return err
	}
	sa := windows.SecurityAttributes{SecurityDescriptor: sd}
	sa.Length = uint32(unsafe.Sizeof(sa))
	p, err := windows.UTF16PtrFromString(dir)
	if err != nil {
		return err
	}
	return windows.CreateDirectory(p, &sa)
}

func (s *desktopStorage) save(loc location) error {
	if err := privateDirectory(filepath.Dir(s.pointer)); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(s.pointer), ".flowlens-location-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	err = json.NewEncoder(f).Encode(loc)
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	if err = os.Rename(f.Name(), s.pointer); err != nil {
		return err
	}
	s.location = loc
	return nil
}

func (s *desktopStorage) validate(target string, copyData bool) (string, error) {
	path, err := dataPath(target)
	if err != nil || withinDirectory(s.install, path) || withinDirectory(path, s.install) ||
		withinDirectory(s.Current, path) || withinDirectory(path, s.Current) || withinDirectory(path, s.pointer) {
		return "", errLocation
	}
	if copyData {
		return path, emptyDirectory(path)
	}
	if !hasData(path) {
		return "", errors.New("所选目录没有可识别的 FlowLens 数据，请选择复制当前数据到空目录")
	}
	return path, nil
}

func (s *desktopStorage) change(action, path string) error {
	if s.Environment {
		return errors.New("当前目录由 FLOWLENS_DATA_DIR 指定，请修改该环境变量后重启")
	}
	if action == "cancel" {
		return s.save(location{Current: s.Current})
	}
	if action != "copy" && action != "use" {
		return errors.New("请选择复制数据或使用已有数据")
	}
	dest, err := s.validate(path, action == "copy")
	if err != nil {
		return err
	}
	return s.save(location{Current: s.Current, Pending: dest, Copy: action == "copy"})
}

func (s *desktopStorage) activate() error {
	dest, err := s.validate(s.Pending, s.Copy)
	if err != nil {
		return err
	}
	if s.Copy {
		// Do not duplicate a live/interrupted system proxy recovery journal.
		if _, err := os.Lstat(filepath.Join(s.Current, "previous-proxy.json")); !errors.Is(err, fs.ErrNotExist) {
			return errors.New("请先正常关闭系统代理")
		}
		if err := privateDirectory(dest); err != nil {
			return err
		}
		// CopyFS refuses to overwrite files. Keep the source and old pointer on
		// every error, including a full drive or links in an imported directory.
		src, err := os.OpenRoot(s.Current)
		if err != nil {
			return err
		}
		defer src.Close()
		if err = fs.WalkDir(src.FS(), ".", func(_ string, d fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if !d.IsDir() && !d.Type().IsRegular() {
				return errLocation
			}
			return nil
		}); err != nil {
			return err
		}
		if err = os.CopyFS(dest, src.FS()); err != nil {
			return err
		}
	}
	return s.save(location{Current: dest})
}

func resolveStorage(base, exe, override string) (*desktopStorage, error) {
	s := &desktopStorage{Default: filepath.Join(base, "FlowLens"), pointer: filepath.Join(base, "FlowLens-location.json"), install: filepath.Dir(exe)}
	if desktop, err := winservice.DesktopExecutable(exe); err == nil {
		s.install = filepath.Dir(desktop)
	}
	if scoop := scoopData(exe); scoop != "" {
		s.Scoop = scoop
		s.pointer = filepath.Join(filepath.Dir(scoop), "location.json")
		s.install = filepath.Dir(s.install)
	}
	if override != "" {
		dir, err := dataPath(override)
		if err != nil || withinDirectory(s.install, dir) || withinDirectory(dir, s.install) {
			return nil, errLocation
		}
		if err = privateDirectory(dir); err != nil {
			return nil, err
		}
		s.Current, s.Environment = dir, true
		return s, nil
	}
	b, err := os.ReadFile(s.pointer)
	if err == nil {
		if json.Unmarshal(b, &s.location) != nil || s.Current == "" {
			return nil, errMissingData
		}
		dir, err := dataPath(s.Current)
		if err != nil || !strings.EqualFold(dir, s.Current) {
			return nil, errMissingData
		}
		if st, err := os.Stat(dir); err != nil || !st.IsDir() {
			return nil, errMissingData
		}
		if s.Pending != "" {
			if err = s.activate(); err != nil {
				s.Warning = "切换数据目录失败，仍使用原目录。请检查权限、磁盘空间和目标目录，重新选择或取消切换。"
			}
		}
		return s, nil
	}
	if !errors.Is(err, fs.ErrNotExist) {
		return nil, err
	}
	if s.Scoop != "" {
		old, err := ConfigDirectory(base)
		if err != nil {
			return nil, err
		}
		if hasData(s.Scoop) || (!hasData(old) && old == s.Default && emptyDirectory(old) == nil) {
			dir, err := dataPath(s.Scoop)
			if err != nil {
				return nil, err
			}
			if err = privateDirectory(dir); err != nil {
				return nil, err
			}
			s.Current = dir
			return s, nil
		}
	}
	if err = migrateConfiguration(base); err != nil {
		return nil, err
	}
	s.Current = s.Default
	return s, nil
}

func NewWindowsDesktop() (*Engine, error) {
	base, err := os.UserConfigDir()
	if err != nil {
		return nil, err
	}
	exe, err := os.Executable()
	if err != nil {
		return nil, err
	}
	storage, err := resolveStorage(filepath.Clean(base), exe, os.Getenv("FLOWLENS_DATA_DIR"))
	if err != nil {
		return nil, err
	}
	return newEngineAt(storage.Current, platformState{storage: storage})
}

func (e *Engine) dataDirectoryAPI(w http.ResponseWriter, r *http.Request) {
	s := e.platform.storage
	if s == nil {
		http.NotFound(w, r)
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	switch r.Method {
	case http.MethodPost:
		var in struct {
			Action, Path string
			Confirm      bool
		}
		dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 32768))
		dec.DisallowUnknownFields()
		if dec.Decode(&in) != nil || dec.Decode(new(any)) != io.EOF || !in.Confirm {
			send(w, nil, errors.New("请确认数据目录变更"))
			return
		}
		if err := s.change(in.Action, in.Path); err != nil {
			send(w, nil, err)
			return
		}
		s.Warning = ""
	case http.MethodGet:
	default:
		http.Error(w, "GET or POST required", 405)
		return
	}
	send(w, s, nil)
}

func (e *Engine) desktopStatus(status map[string]any) {
	status["portable"] = winservice.Portable()
	if s := e.platform.storage; s != nil {
		s.mu.Lock()
		status["dataDirectory"] = s.Current
		status["storageWarning"] = s.Warning
		s.mu.Unlock()
	}
}
