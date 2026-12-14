package engine

import (
	"archive/zip"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

const releasePage = "https://github.com/w89588/FlowLens/releases/latest"
const releaseAPI = "repos/w89588/FlowLens/releases/"
const maxUpdateBytes = 512 << 20

type appUpdateState struct {
	started bool
	wake    chan struct{}
	mu      sync.Mutex
	status  appUpdateStatus
	cancel  context.CancelFunc
}

type appUpdateStatus struct {
	Auto      bool   `json:"automatic"`
	LastCheck int64  `json:"lastCheck,omitempty"`
	NextCheck int64  `json:"nextCheck,omitempty"`
	Portable  bool   `json:"portable,omitempty"`
	Current   string `json:"current"`
	Target    string `json:"target"`
	Stage     string `json:"stage"`
	Version   string `json:"version,omitempty"`
	Name      string `json:"name,omitempty"`
	SHA256    string `json:"sha256,omitempty"`
	Size      int64  `json:"size,omitempty"`
	Received  int64  `json:"received"`
	ViaGH     bool   `json:"viaGH"`
	Signed    bool   `json:"signed"`
	Message   string `json:"message,omitempty"`
	APKCount  int    `json:"apkCount,omitempty"`
	APKBytes  int64  `json:"apkBytes,omitempty"`
	assetID   int64
}

func (s appUpdateStatus) busy() bool {
	return s.Stage == "checking" || s.Stage == "downloading" || s.Stage == "verifying"
}

func currentAppStatus() appUpdateStatus {
	target := "unsupported"
	switch runtime.GOOS + "/" + runtime.GOARCH {
	case "windows/amd64":
		target = "windows-x64"
	case "linux/arm64":
		if mobileTunnel {
			target = "harmonyos-arm64"
		}
	case "linux/amd64":
		if mobileTunnel {
			target = "harmonyos-x64"
		}
	case "android/arm64":
		target = "android-arm64"
	}
	portable := false
	if target == "windows-x64" {
		if exe, err := os.Executable(); err == nil {
			info, err := os.Stat(filepath.Join(filepath.Dir(exe), "FlowLens.exe"))
			portable = err == nil && info.Mode().IsRegular()
		}
	}
	return appUpdateStatus{Current: Version, Target: target, Stage: "idle", Portable: portable}
}

var appVersionRE = regexp.MustCompile("^(0|[1-9][0-9]{0,8})[.](0|[1-9][0-9]{0,8})[.](0|[1-9][0-9]{0,8})$")

func appVersionParts(v string) ([]int, error) {
	parts := appVersionRE.FindStringSubmatch(v)
	if parts == nil {
		return nil, errors.New("版本号格式无效，仅支持三段式正式版本号")
	}
	var out []int
	for _, p := range parts[1:] {
		n, _ := strconv.Atoi(p)
		out = append(out, n)
	}
	return out, nil
}

func parseAppRelease(data []byte, s appUpdateStatus) (appUpdateStatus, error) {
	var release struct {
		Tag               string `json:"tag_name"`
		Prerelease, Draft bool
		Assets            []struct {
			ID, Size            int64
			Name, State, Digest string
		}
	}
	if json.Unmarshal(data, &release) != nil || release.Draft || release.Prerelease {
		return s, errors.New("没有可用的正式发布版本")
	}
	current, err := appVersionParts(s.Current)
	if err != nil {
		return s, err
	}
	version := strings.TrimPrefix(release.Tag, "v")
	latest, err := appVersionParts(version)
	if err != nil {
		return s, err
	}
	s.Version = version
	if slices.Compare(current, latest) >= 0 {
		s.Stage = "latest"
		return s, nil
	}
	prefix := "FlowLens-" + version + "-" + s.Target
	var names []string
	switch s.Target {
	case "windows-x64":
		names = []string{prefix + "-setup.exe"}
		if s.Portable {
			names = []string{prefix + ".zip"}
		}
	case "harmonyos-arm64":
		names = []string{prefix + "-unsigned.hap"}
	case "harmonyos-x64":
		names = []string{prefix + "-emulator.hap"}
	case "android-arm64":
		names = []string{prefix + ".apk", prefix + "-test.apk"}
	}
	for _, name := range names {
		for _, asset := range release.Assets {
			if asset.Name != name || asset.State != "uploaded" {
				continue
			}
			digest, ok := strings.CutPrefix(asset.Digest, "sha256:")
			hash, err := hex.DecodeString(digest)
			if !ok || err != nil || len(hash) != sha256.Size || asset.ID <= 0 || asset.Size <= 0 || asset.Size > maxUpdateBytes {
				return s, errors.New("发布文件缺少有效的 GitHub SHA-256 摘要或大小超限，已停止在线升级")
			}
			s.Name, s.SHA256, s.Size, s.assetID, s.Stage = name, strings.ToLower(digest), asset.Size, asset.ID, "available"
			return s, nil
		}
	}
	return s, errors.New("此版本没有匹配当前系统和架构的安装包")
}

// Build both paths from constants and numeric IDs. Neither the UI nor release
// metadata can supply an executable, shell command, path, or download URL.
func (e *Engine) readUpdate(ctx context.Context, viaGH bool, id int64, out io.Writer) error {
	path, accept := releaseAPI+"latest", "application/vnd.github+json"
	if id > 0 {
		path, accept = releaseAPI+"assets/"+strconv.FormatInt(id, 10), "application/octet-stream"
	}
	if viaGH {
		return readPrivateRelease(ctx, path, accept, out)
	}
	client := e.updateClient()
	defer client.CloseIdleConnections()
	client.Timeout = 15 * time.Minute
	client.CheckRedirect = func(r *http.Request, via []*http.Request) error {
		host := strings.ToLower(r.URL.Hostname())
		if len(via) > 5 || r.URL.Scheme != "https" || r.URL.User != nil || r.URL.Port() != "" || !(host == "api.github.com" || host == "github.com" || strings.HasSuffix(host, ".githubusercontent.com")) {
			return errors.New("无效的发布文件地址")
		}
		return nil
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://api.github.com/"+path, nil)
	if err != nil {
		return errors.New("发布请求无效")
	}
	req.Header.Set("Accept", accept)
	req.Header.Set("User-Agent", "FlowLens-Update/"+Version)
	resp, err := client.Do(req)
	if err != nil {
		return errors.New("无法连接 GitHub，请检查网络或使用发布页")
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusOK:
		if _, err := io.Copy(out, resp.Body); err != nil {
			return errors.New("读取发布文件失败，请检查网络和磁盘空间")
		}
		return nil
	case http.StatusNotFound:
		return errors.New("没有公开版本或仓库为私有，请登录 GitHub 查看发布页")
	case http.StatusForbidden, http.StatusTooManyRequests:
		return errors.New("GitHub 限制了本次请求，请稍后再试或登录后查看发布页")
	default:
		return fmt.Errorf("GitHub 返回 HTTP %d", resp.StatusCode)
	}
}

type updateWriter struct {
	out      io.Writer
	limit, n int64
	progress func(int64)
}

func (w *updateWriter) Write(p []byte) (int, error) {
	if int64(len(p)) > w.limit-w.n {
		return 0, errors.New("超过预期文件大小")
	}
	n, err := w.out.Write(p)
	w.n += int64(n)
	if w.progress != nil {
		w.progress(w.n)
	}
	return n, err
}

func appUpdateDir(home string) (string, error) {
	dir := filepath.Join(home, "updates")
	if !filepath.IsAbs(home) {
		return "", errors.New("更新目录无效")
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		return "", errors.New("无法创建更新目录")
	}
	info, err := os.Lstat(dir)
	if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return "", errors.New("更新目录不可用")
	}
	return dir, nil
}

var updateAPK = regexp.MustCompile(`^FlowLens-[0-9]+\.[0-9]+\.[0-9]+-android-arm64(-test)?\.apk$`)

// Only manage completed downloads in our private update directory. This also
// finds packages left by a previous process or an older version of the app.
func cachedAPKs(home string) ([]string, int64, error) {
	dir, err := appUpdateDir(home)
	if err != nil {
		return nil, 0, err
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, 0, err
	}
	var files []string
	var size int64
	for _, entry := range entries {
		if !updateAPK.MatchString(entry.Name()) || !entry.Type().IsRegular() {
			continue
		}
		if info, err := entry.Info(); err == nil && info.Mode().IsRegular() {
			files = append(files, filepath.Join(dir, entry.Name()))
			size += info.Size()
		}
	}
	return files, size, nil
}

func verifyUpdateFile(path string, s appUpdateStatus) (bool, error) {
	invalid := errors.New("安装包已变更或 SHA-256 验证失败，请重新下载")
	st, err := os.Lstat(path)
	if err != nil || !st.Mode().IsRegular() || st.Size() != s.Size {
		return false, invalid
	}
	f, err := os.Open(path)
	if err != nil {
		return false, invalid
	}
	defer f.Close()
	opened, err := f.Stat()
	if err != nil || !os.SameFile(st, opened) {
		return false, invalid
	}
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(f, s.Size+1))
	if err != nil || n != s.Size || hex.EncodeToString(h.Sum(nil)) != s.SHA256 {
		return false, invalid
	}
	if strings.HasPrefix(s.Target, "harmonyos-") {
		return false, verifyHap(f, s)
	}
	if s.Portable && s.Target == "windows-x64" && strings.HasSuffix(s.Name, ".zip") {
		z, err := zip.NewReader(f, s.Size)
		if err == nil {
			var app, core, helper bool
			prefix := strings.TrimSuffix(s.Name, ".zip") + "/"
			for _, entry := range z.File {
				name := filepath.ToSlash(entry.Name)
				if entry.UncompressedSize64 == 0 {
					continue
				}
				if name == prefix+"FlowLens.exe" {
					app = true
				}
				if name == prefix+"flowlens-core.exe" {
					core = true
				}
				if name == prefix+"flowlens-tun.exe" {
					helper = true
				}
			}
			if app && core && helper {
				return false, nil
			}
		}
		return false, errors.New("便携包缺少主程序、内核或 TUN 程序，请在发布页核对")
	}
	return verifyPlatformPackage(path, f, s.Size)
}

type appReleaseReader func(context.Context, bool, int64, io.Writer) error

func storeUpdate(ctx context.Context, home string, s appUpdateStatus, read appReleaseReader, progress func(int64)) (bool, error) {
	dir, err := appUpdateDir(home)
	if err != nil {
		return false, err
	}
	saveErr := errors.New("无法保存更新，请检查目录权限及剩余空间")
	f, err := os.CreateTemp(dir, ".flowlens-*"+filepath.Ext(s.Name))
	if err != nil {
		return false, saveErr
	}
	tmp := f.Name()
	defer os.Remove(tmp)
	w := &updateWriter{out: f, limit: s.Size, progress: progress}
	err = read(ctx, s.ViaGH, s.assetID, w)
	closeErr := f.Close()
	if err != nil {
		return false, err
	}
	if closeErr != nil || w.n != s.Size {
		return false, errors.New("下载不完整，请重试")
	}
	signed, err := verifyUpdateFile(tmp, s)
	if err != nil {
		return false, err
	}
	if ctx.Err() != nil {
		return false, errors.New("下载已取消或超时")
	}
	if err = markUpdateSource(tmp); err != nil {
		return false, err
	}
	target := filepath.Join(dir, s.Name)
	if err = os.Rename(tmp, target); err != nil {
		return false, saveErr
	}
	return signed, nil
}

func (e *Engine) startAppDownload(s appUpdateStatus) {
	// Called while holding the update mutex. Use the engine lifetime instead
	// of the short HTTP request, so navigating away does not corrupt a file.
	state := &e.appUpdates
	parent := e.lifecycle
	if parent == nil {
		parent = context.Background()
	}
	ctx, cancel := context.WithTimeout(parent, 15*time.Minute)
	state.cancel = cancel
	state.status.Stage, state.status.Message, state.status.Received = "downloading", "", 0
	go func() {
		defer cancel()
		signed, err := storeUpdate(ctx, e.home, s, e.readUpdate, func(n int64) {
			state.mu.Lock()
			state.status.Received = n
			state.mu.Unlock()
		})
		state.mu.Lock()
		defer state.mu.Unlock()
		state.cancel = nil
		state.status.Signed = signed
		if err != nil {
			state.status.Stage, state.status.Message = "available", err.Error()
			if ctx.Err() == context.Canceled {
				state.status.Message = "已取消下载"
			}
			return
		}
		state.status.Stage = "ready"
	}()
}

func (e *Engine) appUpdate(w http.ResponseWriter, r *http.Request) {
	var cmd struct {
		Action, SHA256   string
		ViaGH, Confirmed bool
	}
	if r.Method == http.MethodPost {
		dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 2048))
		dec.DisallowUnknownFields()
		if dec.Decode(&cmd) != nil || dec.Decode(&struct{}{}) != io.EOF || cmd.Action == "" {
			send(w, nil, errors.New("更新请求无效"))
			return
		}
	} else if r.Method != http.MethodGet {
		http.Error(w, "GET / POST", http.StatusMethodNotAllowed)
		return
	}
	status, err := e.runUpdate(r.Context(), cmd.Action, cmd.ViaGH, cmd.Confirmed, cmd.SHA256)
	if s, ok := status.(appUpdateStatus); ok && s.Target == "android-arm64" && !s.busy() {
		files, size, _ := cachedAPKs(e.home)
		s.APKCount, s.APKBytes = len(files), size
		status = s
	}
	send(w, status, err)
}

func (e *Engine) runUpdate(ctx context.Context, action string, viaGH, confirmed bool, digest string) (any, error) {
	state := &e.appUpdates
	state.mu.Lock()
	defer state.mu.Unlock()
	if state.status.Current == "" {
		state.status = currentAppStatus()
	}
	old := state.status
	if action == "" {
		return old, nil
	}
	if action == "cancel" {
		if state.cancel != nil {
			state.cancel()
		}
		return old, nil
	}
	if !confirmed {
		return nil, errors.New("请先确认本次更新操作")
	}
	if action == "page" {
		return old, openAppUpdate(releasePage)
	}
	if old.Target == "unsupported" {
		return nil, errors.New("此平台请在 GitHub 发布页手动下载")
	}
	if old.busy() {
		return nil, errors.New("更新任务正在进行中")
	}
	if action == "auto-on" || action == "auto-off" {
		return e.setReleaseAuto(action == "auto-on")
	}
	if action == "check" {
		if viaGH && old.Target != "windows-x64" {
			return nil, errors.New("此平台请在浏览器登录 GitHub")
		}
		return e.checkReleaseLocked(ctx, viaGH, false, time.Now(), e.readUpdate), nil
	}
	if action == "clear-apks" && old.Target == "android-arm64" && !viaGH && digest == old.SHA256 {
		files, _, err := cachedAPKs(e.home)
		if err != nil {
			return nil, errors.New("无法读取应用内的更新目录")
		}
		var failed bool
		for _, file := range files {
			if err := os.Remove(file); err != nil && !os.IsNotExist(err) {
				failed = true
			}
		}
		if old.Stage == "ready" {
			state.status.Stage, state.status.Received, state.status.Signed = "available", 0, false
		}
		state.status.Message = ""
		if failed {
			state.status.Message = "部分安装包未能删除，请重试"
		}
		return state.status, nil
	}
	if digest == "" || digest != old.SHA256 || viaGH != old.ViaGH {
		return nil, errors.New("发布信息已变化，请重新检查")
	}
	if action == "download" && old.Stage == "available" {
		e.startAppDownload(old)
		return state.status, nil
	}
	if old.Stage != "ready" {
		return nil, errors.New("没有已校验的安装包")
	}
	dir, err := appUpdateDir(e.home)
	if err != nil {
		return nil, err
	}
	if action == "folder" {
		return old, openAppUpdate(dir)
	}
	hap := strings.HasPrefix(old.Target, "harmonyos-")
	canExport := hap || old.Target == "android-arm64"
	canInstall := old.Target == "windows-x64" || old.Target == "android-arm64"
	if !(action == "export" && canExport || action == "install" && canInstall) {
		return nil, errors.New("不支持的升级操作")
	}
	if old.Target == "windows-x64" && (old.Portable || !old.Signed) {
		return nil, errors.New("未签名的测试包仅支持打开下载目录")
	}
	path := filepath.Join(dir, old.Name)
	state.status.Stage = "verifying"
	state.mu.Unlock()
	signed, err := verifyUpdateFile(path, old)
	state.mu.Lock()
	state.status.Stage = "ready"
	if err != nil || signed != old.Signed {
		state.status.Stage, state.status.Message = "available", "安装包校验失败，请重新下载"
		return state.status, nil
	}
	if hap {
		// Return only the verified basename to the system document picker.
		return map[string]string{"hapName": old.Name}, nil
	}
	if old.Target == "android-arm64" {
		// Android resolves the verified asset under its own private filesDir.
		// Do not pass a filesystem path through Flutter to the installer.
		return map[string]string{"apkName": old.Name}, nil
	}
	return old, openAppUpdate(path)
}
