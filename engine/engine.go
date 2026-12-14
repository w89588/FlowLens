package engine

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/component/profile/cachefile"
	"io"
	"maps"
	"net"
	"net/http"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/metacubex/mihomo/tunnel/statistic"
	"github.com/mintfog/sniffy/capture/types"
	"github.com/mintfog/sniffy/internal/api"
	"github.com/mintfog/sniffy/internal/app"
	"github.com/mintfog/sniffy/internal/platform"
)

type Config struct{}

func (Config) GetAddress() string             { return "127.0.0.1" }
func (Config) GetPort() int                   { return 17891 }
func (Config) GetBufferSize() int             { return 4096 }
func (Config) GetReadTimeout() time.Duration  { return 30 * time.Second }
func (Config) GetWriteTimeout() time.Duration { return 30 * time.Second }
func (Config) IsLoggingEnabled() bool         { return false }
func (Config) GetThreads() int                { return 5 }

type Engine struct {
	liveConfig                   *activeProfileConfig
	trial                        *profileTrial
	insights                     trafficInsights
	ruleStats                    ruleCounters
	changes                      changeHub
	captureWorkspace             captureWorkspace
	udp                          C.Listener
	dashboard                    dashboardState
	theme                        string
	sidebar                      sidebarPrefs
	preferredLAN                 bool
	mu                           sync.Mutex
	liveMu                       sync.Mutex
	live                         map[uint64]net.Conn
	history                      history
	diagnostics                  tlsDiagnostics
	https                        HTTPSSettings
	capture                      atomic.Pointer[Capture]
	proxyPort, apiPort, pairPort atomic.Int32
	preferredPort                int
	home, token, addr, warning   string
	health                       networkHealth
	topology                     topologyState
	smart                        smartRouting
	profile                      Profile
	library                      profileLibrary
	timings                      requestTimings
	report                       diagnosticReport
	appUpdates                   appUpdateState
	resident                     residentState
	tunPrefs                     TunPreferences
	geo                          geoStatus
	lifecycle                    context.Context
	app                          *app.App
	api                          *api.Server
	handler                      http.Handler
	http                         *http.Server
	listener                     C.Listener
	cancel                       context.CancelFunc
	platform                     platformState
	managingService              bool // guarded by mu, including TUN entry changes
	pairing                      pairing
	mcp                          mcpState
	marks                        sessionMarks // guarded by mu
}

func token() string { var b [32]byte; rand.Read(b[:]); return hex.EncodeToString(b[:]) }
func (e *Engine) Endpoint() string {
	b, _ := json.Marshal(map[string]string{"base": "http://" + e.addr, "token": e.token})
	return string(b)
}

func New(base string) (*Engine, error) {
	if err := migrateConfiguration(base); err != nil {
		return nil, err
	}
	return newEngineAt(filepath.Join(base, "FlowLens"), platformState{})
}

func newEngineAt(dir string, initial platformState) (*Engine, error) {
	platform.FlowLensHome = dir
	home, err := platform.ConfigDir()
	if err != nil {
		return nil, err
	}
	C.SetHomeDir(home)
	inbound.SetAllowedIPs(proxySourcePrefixes())
	e := &Engine{home: home, platform: initial, token: token(), live: make(map[uint64]net.Conn)}
	e.restorePriorProxy()
	if err = e.initGeo(); err != nil {
		return nil, err
	}
	e.preferredPort = readPreferredPort(home)
	e.theme, e.preferredLAN = readTheme(home), readLAN(home)
	e.sidebar = readSidebar(home)
	e.loadResident()
	e.loadTunPrefs()
	p, err := e.loadRouting()
	if err != nil {
		return nil, err
	}
	tunnel.Inspect = e.inspect
	tunnel.OnFlowLensRoute = func(m *C.Metadata, r C.Rule, conn C.Connection) {
		row := record(e.history.next.Add(1), m, r)
		row.Chain = append([]string(nil), conn.Chains()...)
		e.history.add(row)
	}
	types.FlowLensDial = e.dial
	types.FlowLensTrace = e.timings.trace
	types.FlowLensBody = traceBody
	e.app, err = app.Build(Config{}, false)
	if err != nil {
		return nil, err
	}
	e.app.Engine.SetCaptureScope(nil)
	// Register Sniffy's bypass-list adapter. This does not start a TUN device.
	e.app.EnableTun(nil)
	e.initDiagnostics()
	e.https, err = readHTTPS(home)
	if err != nil {
		e.warning = httpsReadWarning
	}
	e.app.Service.StartRecording()
	if err = e.setCapture(Capture{Mode: "off"}); err != nil {
		return nil, err
	}
	if err = e.apply(p, false); err != nil {
		e.warning = "已保存配置不可用，网络入口保持关闭。" + err.Error()
		e.profile = p
	}
	a := e.app
	e.api = api.New(a.Service, a.Pipeline, a.Plugins, a, "", e.token)
	e.api.SetRequestSender(a)
	e.api.SetWebSocketComposer(a)
	e.handler = e.api.LocalHandler()
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return nil, err
	}
	e.addr = ln.Addr().String()
	e.apiPort.Store(int32(ln.Addr().(*net.TCPAddr).Port))
	e.http = &http.Server{Handler: http.HandlerFunc(e.serve), ReadHeaderTimeout: 5 * time.Second, IdleTimeout: 30 * time.Second}
	ctx, cancel := context.WithCancel(context.Background())
	e.cancel = cancel
	e.lifecycle = ctx
	e.startInsights(ctx)
	e.startSmart(ctx)
	e.startNetworkHealth(ctx)
	e.startCaptureWorkspace(ctx)
	e.watchSessions(ctx)
	e.recoverNetwork()
	e.startReconnect(ctx)
	go e.http.Serve(ln)
	go e.autoUpdate(ctx)
	go e.autoGeo(ctx)
	return e, nil
}
func (e *Engine) Close() {
	e.closeMCP()
	e.stopTrial()
	e.cancel()
	e.stopCaptureWorkspace()
	e.closePairing()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	_ = e.http.Shutdown(ctx)
	e.mu.Lock()
	defer e.mu.Unlock()
	e.stopNetwork()
	e.stopInsights()
	e.api.StopHub(ctx)
	_ = e.app.Stop()
	app.CloseFileLog()
	closeProviders(e.liveConfig)
	executor.Shutdown()
	if c := cachefile.Cache(); c != nil && c.DB != nil {
		_ = c.Close()
	}
}
func (e *Engine) start(port int, lan bool) error {
	if e.listener != nil {
		return errors.New("请先关闭当前代理")
	}
	if port < 0 || port > 65535 {
		return errors.New("端口无效")
	}
	if e.warning != "" && tunnel.Status() != tunnel.Running {
		return errors.New(e.warning)
	}
	// A free ephemeral TCP port can still be reserved for UDP on Windows.
	// Retry only when the caller explicitly asked for an automatic port.
	for attempt := 0; ; attempt++ {
		candidate := port
		if candidate == 0 {
			// Windows assigns consecutive TCP ports that can fall in a long
			// block reserved for UDP by virtual network adapters.
			var b [2]byte
			rand.Read(b[:])
			candidate = 20000 + int(binary.BigEndian.Uint16(b[:]))%28000
		}
		l, u, err := bindProxySockets(candidate, lan, nil)
		if err != nil {
			if port == 0 && attempt < 15 {
				continue
			}
			return err
		}
		e.udp, e.listener = u, l
		e.proxyPort.Store(int32(candidate))
		e.dashboard.started = time.Now()
		return nil
	}
}
func (e *Engine) stopNetwork() error {
	if err := e.switchEntry("manual"); err != nil {
		// Leave the local listener alive until Windows proxy cleanup succeeds.
		return err
	}
	_ = e.setCapture(Capture{Mode: "off"})
	e.closeProxySockets()
	e.dashboard.started = time.Time{}
	e.smartReset()
	e.proxyPort.Store(0)
	statistic.DefaultManager.Range(func(t statistic.Tracker) bool { _ = t.Close(); return true })
	return nil
}
func send(w http.ResponseWriter, v any, err error) {
	w.Header().Set("Content-Type", "application/json")
	if err != nil {
		w.WriteHeader(400)
		v = map[string]any{"message": err.Error(), "success": false}
	} else {
		v = map[string]any{"data": v, "success": true}
	}
	_ = json.NewEncoder(w).Encode(v)
}
func eq(a, b string) bool { return b != "" && subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1 }
func (e *Engine) serve(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	if r.Header.Get("Origin") != "" || r.Host != e.addr {
		http.Error(w, "origin denied", 403)
		return
	}
	if e.serveMCP(w, r) {
		return
	}
	if !eq(r.Header.Get("Authorization"), "Bearer "+e.token) {
		http.Error(w, "unauthorized", 401)
		return
	}
	e.dispatch(w, r, false)
}
func (e *Engine) dispatch(w http.ResponseWriter, r *http.Request, remote bool) {
	// Old paired desktops use the previous prefix. Normalize it before
	// checking remote permissions so both versions share one policy.
	if remote && strings.HasPrefix(r.URL.Path, "/procs/") {
		r.URL.Path = "/flowlens/" + strings.TrimPrefix(r.URL.Path, "/procs/")
	}
	path := r.URL.Path
	limit := int64(20 << 20)
	if !remote && path == "/flowlens/backup" {
		limit = 90 << 20
	}
	r.Body = http.MaxBytesReader(w, r.Body, limit)
	if strings.HasPrefix(path, "/api/") {
		if !allowed(path, r.Method, remote) {
			http.Error(w, "not exposed", 403)
			return
		}
		if path == "/api/server-certs" && r.Method == http.MethodPost {
			e.importServerCert(w, r)
			return
		}
		e.handler.ServeHTTP(w, r)
		return
	}
	if path == "/flowlens/status" && r.Method == "GET" {
		e.mu.Lock()
		defer e.mu.Unlock()
		up, down := statistic.DefaultManager.Now()
		status := map[string]any{"port": e.proxyPort.Load(), "capture": e.capture.Load(), "mode": tunnel.Mode().String(), "warning": e.warning, "upload": up, "download": down, "system": e.platform.system, "tun": e.tunActive(), "paired": e.pairing.active.Load()}
		e.mcpStatus(status, remote)
		if c, _ := status["capture"].(*Capture); remote && c != nil && c.ProfileID != "" {
			// Paired viewers do not have access to local profile metadata.
			status["capture"] = Capture{Mode: c.Mode}
		}
		status["version"] = Version
		status["changes"] = true
		if !remote {
			status["markRevision"] = e.marks.revision
			status["theme"] = themeMode(e.theme)
			status["sidebarCollapsed"] = e.sidebar.Main
			status["captureSidebarCollapsed"] = e.sidebar.Capture
			status["lan"], status["preferredLan"] = e.lanActive(), e.preferredLAN
			status["https"] = e.https
			status["subscriptionNotice"] = e.subscriptionStatus(time.Now())
			status["libraryRevision"] = e.library.Revision
			status["startup"] = startupEnabled()
			status["preferredPort"] = e.preferredPort
			e.residentStatus(status)
			e.sceneStatus(status)
			status["trialUntil"] = e.trialUntil()
			status["timeline"] = true
			status["appUpdate"] = e.updateNotice()
			status["smartRevision"] = e.smartRevision()
		}
		send(w, status, nil)
		return
	}
	if path == "/flowlens/timing" && r.Method == "GET" {
		send(w, e.timings.snapshot(r.URL.Query().Get("flow")), nil)
		return
	}
	if path == "/flowlens/changes" && r.Method == "GET" {
		e.streamChanges(w, r)
		return
	}
	if path == "/flowlens/history" && r.Method == "GET" {
		// Paired viewers receive only the same fixed outcome text as the
		// change feed. HTTPS settings and diagnostic records stay local.
		send(w, e.annotateTLS(e.history.list(500)), nil)
		return
	}
	if remote {
		http.Error(w, "device permission required", 403)
		return
	}
	if e.manageMCP(w, r) {
		return
	}
	switch path {
	case "/flowlens/session-marks":
		e.sessionMarksAPI(w, r)
		return
	case "/flowlens/dashboard":
		if r.Method != http.MethodGet {
			http.Error(w, "GET required", 405)
			return
		}
		send(w, e.dashboardSnapshot(), nil)
		return
	case "/flowlens/theme", "/flowlens/lan", "/flowlens/sidebar":
		e.devicePreference(w, r)
		return
	case "/flowlens/timeline":
		if r.Method != "GET" {
			http.Error(w, "GET required", 405)
			return
		}
		v, err := e.captureTimeline(r)
		send(w, v, err)
		return
	case "/flowlens/insights":
		e.insightsAPI(w, r)
		return
	case "/flowlens/rule-hits":
		if r.Method != "GET" {
			http.Error(w, "GET required", 405)
			return
		}
		e.mu.Lock()
		stats := e.ruleStats.view(e.library.Revision)
		e.mu.Unlock()
		send(w, stats, nil)
		return
	case "/flowlens/data-directory":
		e.dataDirectoryAPI(w, r)
		return
	case "/flowlens/tun-service":
		e.tunServiceAPI(w, r)
		return
	case "/flowlens/smart-routing":
		e.smartAPI(w, r)
		return
	case "/flowlens/topology":
		e.topologyAPI(w, r)
		return
	case "/flowlens/network-health":
		e.networkHealthAPI(w, r)
		return
	case "/flowlens/rule-market":
		e.ruleMarket(w, r)
		return
	case "/flowlens/report":
		e.reportAPI(w, r)
		return
	case "/flowlens/app-update":
		e.appUpdate(w, r)
		return
	case "/flowlens/workspace":
		e.workspaceAPI(w, r)
		return
	case "/flowlens/library":
		e.libraryAPI(w, r)
		return
	case "/flowlens/resident":
		e.residentAPI(w, r)
		return
	case "/flowlens/network":
		e.networkAPI(w, r)
		return
	case "/flowlens/geo":
		e.geoAPI(w, r)
		return
	case "/flowlens/backup":
		e.backupAPI(w, r)
		return
	case "/flowlens/dns-test":
		if r.Method != http.MethodPost {
			http.Error(w, "POST required", 405)
			return
		}
		e.testDNS(w, r)
		return
	case "/flowlens/config":
		e.configEditor(w, r)
		return
	case "/flowlens/filters":
		e.captureFilters(w, r)
		return
	}
	if r.Method == "GET" {
		if path == "/flowlens/ca" {
			v, err := e.caStatus()
			send(w, v, err)
			return
		}
		e.mu.Lock()
		defer e.mu.Unlock()
		switch path {
		case "/flowlens/https":
			send(w, e.https, nil)
		case "/flowlens/https/diagnostics":
			send(w, e.diagnosticsList(), nil)
		case "/flowlens/pair-addresses":
			addresses, err := pairAddresses()
			send(w, addresses, err)
		case "/flowlens/claim":
			send(w, e.pairing.pending.Swap(nil), nil)
		case "/flowlens/profile":
			p := e.profile
			p.Overrides = maps.Clone(p.Overrides)
			for k := range p.Overrides {
				p.Overrides[k] = true
			}
			send(w, struct {
				Profile
				Revision string `json:"revision"`
			}{p, e.library.Revision}, nil)
		case "/flowlens/nodes":
			send(w, nodes(e.library.Revision), nil)
		case "/flowlens/connections":
			send(w, statistic.DefaultManager.Snapshot(), nil)
		default:
			http.NotFound(w, r)
		}
		return
	}
	if r.Method != "POST" {
		http.Error(w, "POST required", 405)
		return
	}
	if path == "/flowlens/https" {
		e.updateHTTPS(w, r)
		return
	}
	var cmd struct {
		Port              int
		SHA256            string
		LAN               *bool
		Enabled           bool
		Mode, Name, Group string
		Profile           Profile
		Revision          string
		Capture           Capture
		Host              string
	}
	if err := json.NewDecoder(r.Body).Decode(&cmd); err != nil && err != io.EOF {
		send(w, nil, err)
		return
	}
	if path == "/flowlens/refresh" {
		send(w, nil, e.refresh(r.Context(), cmd.Profile, cmd.Revision))
		return
	}
	if path == "/flowlens/ca/install" {
		send(w, nil, e.installCA(cmd.SHA256))
		return
	}
	if path == "/flowlens/speed" {
		sample := e.insights.probe(cmd.Name)
		delay, err := speed(r.Context(), cmd.Name)
		if r.Context().Err() == nil {
			sample(delay, err)
		}
		send(w, delay, err)
		return
	}
	if path == "/flowlens/pair" {
		v, err := e.pair(cmd.Enabled, cmd.LAN != nil && *cmd.LAN, cmd.Host, cmd.Mode == "invite")
		send(w, v, err)
		return
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	var err error
	if e.trial != nil && (path == "/flowlens/profile" || path == "/flowlens/mode" || path == "/flowlens/select") {
		send(w, nil, errTrialActive)
		return
	}
	switch path {
	case "/flowlens/start":
		lan := e.preferredLAN
		if cmd.LAN != nil {
			lan = *cmd.LAN
		}
		err = e.start(cmd.Port, lan)
	case "/flowlens/stop":
		err = e.stopNetwork()
	case "/flowlens/system":
		err = e.setEntryEnabled("system", cmd.Enabled)
	case "/flowlens/tun":
		if r.Method != http.MethodPost {
			http.Error(w, "POST required", 405)
			return
		}
		err = e.manualTun(r.Context(), cmd.Enabled)
	case "/flowlens/entry":
		err = e.switchEntry(cmd.Mode)
	case "/flowlens/startup":
		err = e.configureStartup(cmd.Enabled)
	case "/flowlens/port":
		err = e.setPort(cmd.Port)
	case "/flowlens/profile":
		if cmd.Revision != "" && e.library.Revision != cmd.Revision {
			err = staleLibrary
			break
		}
		cmd.Profile.Overrides = nil
		cmd.Profile.Usage = nil
		cmd.Profile.FetchedAt = 0
		cmd.Profile.Follow = cmd.Profile.URL != ""
		err = e.apply(cmd.Profile, true)
		if err == nil {
			e.warning = ""
		}
	case "/flowlens/capture":
		err = e.setCapture(cmd.Capture)
	case "/flowlens/clear":
		e.clearSessions()
	case "/flowlens/mode":
		err = e.setProfileMode(cmd.Mode)
	case "/flowlens/select":
		// Older clients do not send a revision. A choice made from a snapshot
		// must never mutate a new subscription with identical display names.
		if cmd.Revision != "" && cmd.Revision != e.library.Revision {
			err = staleLibrary
			break
		}
		previous := ""
		if proxy, ok := tunnel.AllProxies()[cmd.Group]; ok {
			if g, ok := proxy.Adapter().(interface{ Now() string }); ok {
				previous = g.Now()
			}
		}
		if err = choose(cmd.Group, cmd.Name); err == nil {
			e.smartManual(cmd.Group)
			p := e.profile
			p.Selections = maps.Clone(e.profile.Selections)
			if p.Selections == nil {
				p.Selections = map[string]string{}
			}
			p.Selections[cmd.Group] = cmd.Name
			if err = e.save(p); err == nil {
				e.profile = p
			} else if previous != "" {
				err = errors.Join(err, choose(cmd.Group, previous))
			}
		}
	default:
		err = fmt.Errorf("未知操作 %s", path)
	}
	err = e.trackResident(path, err)
	e.logAction(path, err)
	send(w, nil, err)
}
func allowed(path, method string, remote bool) bool {
	if strings.Contains(path, "..") || strings.Contains(path, "//") {
		return false
	}
	if !remote {
		switch path {
		case "/api/server-certs":
			return method == http.MethodGet || method == http.MethodPost || method == http.MethodDelete
		case "/api/tun/decrypt-bypass":
			return method == http.MethodGet || method == http.MethodDelete
		}
		if host, ok := strings.CutPrefix(path, "/api/tun/decrypt-bypass/"); ok {
			return method == http.MethodDelete && host != "" && !strings.Contains(host, "/")
		}
	}
	for _, p := range []string{"/api/sessions", "/api/stream-sessions", "/api/websocket-sessions", "/api/statistics", "/api/breakpoints", "/api/compose", "/api/intercept/rules", "/api/import", "/api/export", "/api/plugins", "/api/certificate/ca", "/api/ws"} {
		if path == p || strings.HasPrefix(path, p+"/") {
			if remote && (p == "/api/import" || path == "/api/sessions/clear" || p == "/api/plugins" || p == "/api/certificate/ca" || p == "/api/export" || method == "DELETE" && p == "/api/sessions") {
				return false
			}
			return true
		}
	}
	return false
}
