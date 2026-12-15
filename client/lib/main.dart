import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'browser_stub.dart'
    if (dart.library.js_interop) 'browser_web.dart'
    as browser;
import 'gateway.dart';
import 'usb_bridge.dart';
import 'capture_endpoint.dart';
import 'capture_filter.dart';
import 'mcp_config.dart';

part 'traffic.dart';
part 'mihomo_trial.dart';
part 'insights.dart';
part 'rule_board.dart';
part 'quick_actions.dart';
part 'controls.dart';
part 'mcp_settings.dart';
part 'tools.dart';
part 'devices.dart';
part 'https.dart';
part 'mihomo.dart';
part 'mihomo_nodes.dart';
part 'mihomo_routing.dart';
part 'mihomo_dns.dart';
part 'dns_trace.dart';
part 'library.dart';
part 'library_import.dart';
part 'tun_service.dart';
part 'data_directory.dart';
part 'network_options.dart';
part 'diagnostic_report.dart';
part 'app_update.dart';
part 'changes.dart';
part 'route_details.dart';
part 'maintenance.dart';
part 'node_tests.dart';
part 'network_health.dart';
part 'topology.dart';
part 'application_policies.dart';
part 'mihomo_market.dart';
part 'mihomo_board.dart';
part 'resident.dart';
part 'capture_panel.dart';
part 'capture_archive.dart';
part 'capture_requests.dart';
part 'smart_routing.dart';
part 'capture_preview.dart';
part 'config_doctor.dart';
part 'capture_workspace.dart';
part 'windows.dart';
part 'navigation.dart';

part 'appearance.dart';
part 'dashboard.dart';

const mono = TextStyle(
  fontSize: 13,
  height: 1.55,
  fontFamily: 'Consolas',
  fontFamilyFallback: ['monospace', 'Microsoft YaHei UI', 'Noto Sans CJK SC'],
);
const gap = SizedBox(width: 10), space = SizedBox(height: 12);
const divider = Divider(height: 1);
const edge = VerticalDivider(width: 1);
const pretty = JsonEncoder.withIndent('  ');

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (kIsWeb) {
    final loader = FontLoader('Noto Sans CJK SC')
      ..addFont(rootBundle.load('NotoSansSC.ttf'));
    try {
      await loader.load();
    } catch (error) {
      debugPrint('fnOS 字体加载失败，使用备用字体。$error');
    }
  }
  runApp(
    FlowLensApp(
      captureOnly:
          Gateway.desktop &&
          (args.firstOrNull == 'capture' || args.firstOrNull == '--capture'),
    ),
  );
}

class Workbench extends StatefulWidget {
  const Workbench({
    super.key,
    this.gateway,
    this.paired,
    this.captureOnly = false,
  });
  final Gateway? gateway;
  final Gateway? paired;
  final bool captureOnly;
  @override
  State<Workbench> createState() => _Desk();
}

typedef SectionFrame = Widget Function(Widget body, List<Widget> actions);

const httpsPage = 8,
    networkHealthPage = 9,
    topologyPage = 10,
    trafficStatsPage = 11,
    nodeHealthPage = 12,
    dashboardPage = 14;
const pages = [
  '抓包工作台',
  '代理节点',
  'Mihomo 配置',
  '调试规则',
  '断点',
  '插件',
  '设备联动',
  '设置',
  'HTTPS 调试',
  '网络诊断',
  '策略拓扑',
  '流量统计',
  '节点健康',
  '快捷操作',
  '仪表盘',
];
const icons = [
  Icons.insights_rounded,
  Icons.hub_outlined,
  Icons.library_books_outlined,
  Icons.rule_rounded,
  Icons.pause_circle_outline,
  Icons.extension_outlined,
  Icons.devices_rounded,
  Icons.settings_outlined,
  Icons.https_outlined,
  Icons.monitor_heart_outlined,
  Icons.account_tree_outlined,
  Icons.bar_chart_rounded,
  Icons.query_stats_rounded,
  Icons.bolt_outlined,
  Icons.space_dashboard_outlined,
];
const views = ['连接', 'HTTP', 'WebSocket', '流式', '已标记'];
const paths = [
  '/flowlens/history',
  '/api/sessions',
  '/api/websocket-sessions',
  '/api/stream-sessions',
  '/api/sessions',
];

class _Desk extends State<Workbench> with WidgetsBindingObserver {
  bool foreground = true;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground =
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (mounted &&
        state == AppLifecycleState.resumed &&
        page == dashboardPage) {
      unawaited(refresh());
    }
  }

  final liveSummary = _LiveSummary();
  final mihomoDraft = _MihomoDraft();
  CaptureFilter? policy;
  final scaffold = GlobalKey<ScaffoldState>();
  Gateway? local, device;
  final captureWindow = _CaptureWindow();
  final resident = _Resident();
  StreamSubscription<String>? parentMessages;
  Gateway get api => device ?? local!;
  bool get remote => device != null;
  Timer? timer, mcpTimer;
  bool pollingMcp = false;
  DialogRoute<bool>? mcpDialog;
  String? mcpRequestId;
  String dismissedVersion = '';
  String get availableVersion => status['appUpdate'] as String? ?? '';
  _UpdateSession? updates;
  Future<void> openUpdatePage() async {
    if (remote || local == null || widget.captureOnly) return;
    if (local!.manualUpdates) {
      try {
        if (kIsWeb) {
          browser.releasePage();
          return;
        }
        await Gateway.platform.invokeMethod<void>('openReleasePage');
      } catch (_) {
        notify('无法打开浏览器，请在 GitHub 的 w89588/FlowLens 发布页下载新版。');
      }
      return;
    }
    if (updates?.gateway != local) {
      updates?.dispose();
      updates = _UpdateSession(local!, onError: notify);
    }
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => AppUpdatePage._shared(updates!)),
    );
    if (mounted) await refresh(force: true);
  }

  bool quickOpen = false;
  bool booting = true, refreshing = false, working = false;
  bool applyingScene = false;
  String error = '', search = '', app = '', viewID = '';
  final detailsVersion = ValueNotifier<int>(0);
  bool routeDialogOpen = false;
  final filter = TextEditingController();
  int view = 0, page = 0, requestTab = 0, generation = 0;
  UsbForward? usbForward;
  final usbTools = <String, String>{};
  Json status = {}, detail = {}, nodes = {};
  List<Json> rows = [], routes = [], items = [], paused = [];
  Map<String, Json> routeByFlow = {};
  final Map<String, int> speeds = {};
  final batch = _BatchTest();
  final workspace = _CaptureWorkspace();
  final feed = _LiveChanges();
  final Set<String> stars = {};
  bool sidebarCollapsed = false, savingSidebar = false;
  int sidebarRevision = 0;
  String? diagnosticHost;
  double get sidebarWidth => mobile
      ? 0
      : sidebarCollapsed
      ? 68
      : wide
      ? 200
      : 176;
  double get contentWidth =>
      MediaQuery.sizeOf(context).width - (mobile ? 0 : sidebarWidth + 1);
  bool get wide => MediaQuery.sizeOf(context).width >= 1100;
  bool get mobile =>
      MediaQuery.sizeOf(context).width < 750 ||
      (MediaQuery.sizeOf(context).width < 980 &&
          MediaQuery.textScalerOf(context).scale(14) > 17);
  bool get running => (status['port'] ?? 0) != 0;
  String get capture => status['capture']?['mode'] ?? 'off';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    page = widget.captureOnly ? 0 : dashboardPage;
    boot();
  }

  Future<void> boot() async {
    try {
      if (widget.captureOnly && widget.gateway == null) {
        await attachCapture();
      } else {
        local = widget.gateway ?? await Gateway.start();
        device = widget.paired;
      }
      if (remote) {
        view = 1;
        if (!widget.captureOnly) page = 6;
      }
      await refresh();
      if (!mounted) return;
      if (widget.captureOnly && !remote) unawaited(loadFavorites());
      initResident();
      if (!widget.captureOnly && local?.supportsMcp == true) {
        mcpTimer = Timer.periodic(const Duration(seconds: 1), (_) => pollMcp());
      }
      timer = Timer.periodic(
        const Duration(milliseconds: 1500),
        (_) => refresh(),
      );
    } catch (e) {
      error = '$e';
    }
    if (mounted) setState(() => booting = false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    feed.stop();
    batch.cancel();
    timer?.cancel();
    mcpTimer?.cancel();
    updates?.dispose();
    disposeResident();
    unawaited(parentMessages?.cancel());
    unawaited(captureWindow.close());
    filter.dispose();
    detailsVersion.dispose();
    if (!widget.captureOnly || widget.gateway == null) {
      device?.close();
      local?.close();
      removeUSB();
    }
    super.dispose();
  }

  void update(VoidCallback callback) {
    if (mounted) setState(callback);
  }

  void notify(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(s), behavior: SnackBarBehavior.floating),
      );
  }

  Future<void> perform(Future<void> Function() fn) async {
    if (working) return;
    setState(() => working = true);
    try {
      await fn();
      if (mounted) {
        generation++;
        await refresh(force: true);
      }
    } catch (e) {
      notify(e.toString().replaceFirst('Exception: ', ''));
      if (mounted) await refresh(force: true);
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> command(String path, [Object? value = const {}]) =>
      perform(() async {
        await api.post(path, value);
      });
  void resetView() {
    feed.resetDetail();
    workspace.reset();
    feed.snapshot = null;
    rows = [];
    detail = {};
    app = '';
    viewID = '';
    search = '';
    items = [];
    requestTab = 0;
    filter.clear();
    generation++;
    if (routeDialogOpen) detailsVersion.value++;
  }

  Future<void> openSmartRouting() async {
    if (remote || local == null) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => SmartRoutingPage(gateway: local!)),
    );
    if (mounted && !remote) await refresh(force: true);
  }

  void selectPage(int i, {String? host}) {
    if (i == 0 && !widget.captureOnly) {
      openCapture();
      return;
    }
    if (remote && ![0, 3, 4, 6].contains(i)) {
      notify('请先切回本机');
      return;
    }
    if (i == 13) {
      quickActions();
      return;
    }
    if (i == page &&
        (widget.captureOnly || i >= networkHealthPage && i <= nodeHealthPage)) {
      return;
    }
    setState(() {
      diagnosticHost = i == networkHealthPage ? host : null;
      page = i;
      if (widget.captureOnly) {
        final query = filter.value;
        final process = app;
        resetView();
        filter.value = query;
        search = query.text;
        app = process;
      } else {
        resetView();
      }
    });
    refresh(force: true);
  }

  Future<void> refresh({bool force = false}) async {
    if (!mounted || local == null || refreshing && !force) return;
    final key = generation;
    final menuRevision = sidebarRevision;
    refreshing = true;
    final g = api;
    try {
      Json current = await g.read('/flowlens/status');
      if (!mounted || generation != key || g != api) return;
      if (!remote &&
          !widget.captureOnly &&
          !working &&
          !applyingScene &&
          !mihomoDraft.dirty &&
          current['sceneTicket'] is String &&
          ModalRoute.isCurrentOf(context) != false) {
        applyingScene = true;
        try {
          await applyNetworkScene(g, current['sceneTicket'] as String);
          if (!mounted || generation != key || g != api) return;
          current = await g.read('/flowlens/status');
        } finally {
          applyingScene = false;
        }
      }
      if (!mounted || generation != key || g != api) return;
      final Json preferences = remote
          ? await local!.read('/flowlens/status')
          : current;
      if (!mounted || generation != key || g != api) return;
      context.findAncestorStateOfType<_FlowLensAppState>()?.sync(
        preferences['theme'] as String?,
      );
      final compact =
          preferences[widget.captureOnly
              ? 'captureSidebarCollapsed'
              : 'sidebarCollapsed'];
      if (!savingSidebar &&
          menuRevision == sidebarRevision &&
          compact is bool &&
          compact != sidebarCollapsed) {
        setState(() => sidebarCollapsed = compact);
      }
      final libraryChanged =
          current['libraryRevision'] != status['libraryRevision'];
      final summary =
          page == dashboardPage &&
              !remote &&
              !widget.captureOnly &&
              (force || foreground && ModalRoute.isCurrentOf(context) != false)
          ? await liveSummary.fetch(g)
          : null;
      final nextPolicy = page == 0
          ? CaptureFilter.fromJson(await local!.read('/flowlens/filters'))
          : null;
      if (page == 0 &&
          !remote &&
          (view == 1 || view == 4) &&
          current['markRevision'] is int &&
          current['markRevision'] != workspace.markRevision) {
        final Json snapshot = await g.read('/flowlens/session-marks');
        if (!mounted || generation != key || g != api) return;
        if ((snapshot['revision'] as int) >= (workspace.markRevision ?? 0)) {
          setState(() => syncMarks(snapshot));
          if (view == 4) feed.snapshot = null;
        }
      }
      final breaks = widget.captureOnly
          ? await g.list('/api/breakpoints')
          : <Json>[];
      List<Json>? history, data, resources;
      Json? groups;
      if (page == 0 && (force || feed.reconcile)) {
        history = await g.list('/flowlens/history');
        if (view == 0) {
          data = history;
        } else {
          data = await captureSnapshot(g, view, key);
          data.sort(
            (a, b) => (b['seq'] as int? ?? 0).compareTo(a['seq'] as int? ?? 0),
          );
        }
      }
      final currentID = viewID;
      Json? changed;
      if (page == 0 &&
          view > 0 &&
          currentID.isNotEmpty &&
          detail.isNotEmpty &&
          !feed.detailPaused &&
          data != null) {
        for (final r in data) {
          if (r['id'] != currentID) continue;
          if (r['messageCount'] != detail['messageCount'] ||
              r['status'] != detail['status'] ||
              r['response']?['status'] != detail['response']?['status']) {
            changed = await g.read('${paths[view]}/$currentID');
          }
          break;
        }
      }
      if (page == 1 &&
          (force ||
              nodes.isEmpty ||
              libraryChanged ||
              current['smartRevision'] != status['smartRevision'])) {
        groups = await g.read('/flowlens/nodes');
      }
      if (page == 3 || page == 4 || page == 5) {
        resources = await g.list(
          [
            '',
            '',
            '',
            '/api/intercept/rules?pageSize=500',
            '/api/breakpoints/rules',
            '/api/plugins',
          ][page],
        );
      }
      if (!mounted || generation != key || g != api) return;
      setState(() {
        status = current;
        liveSummary.observe(current, summary);
        if (libraryChanged) {
          speeds.clear();
          nodes = {};
        }
        if (current['preferredPort'] is int) port = current['preferredPort'];
        error = '';
        paused = breaks;
        if (history != null) {
          routes = history;
          routeByFlow = {
            for (final r in routes.reversed)
              if (r['flow'] != null) r['flow']: r,
          };
        }
        if (changed != null && currentID == viewID && !feed.detailPaused) {
          detail = changed;
          detailsVersion.value++;
        }
        if (data != null) {
          rows = data;
          feed.snapshot = DateTime.now();
        }
        if (page == 0) {
          syncFilter(nextPolicy);
          if (history != null && view == 0 && viewID.isNotEmpty) {
            final fresh = _visibleRow(viewID);
            if (fresh != null) {
              detail = fresh;
              detailsVersion.value++;
            }
          }
        }
        if (resources != null) items = resources;
        if (groups != null) nodes = groups;
      });
      syncResident();
      connectChanges();
    } catch (e) {
      if (mounted && key == generation) {
        setState(() {
          if (page == 0) syncFilter(null);
          error = '$e';
        });
      }
    } finally {
      refreshing = false;
    }
  }

  Future<bool> confirm(String title, String message, String button) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(button),
            ),
          ],
        ),
      ) ??
      false;
  String rate(dynamic n) => n == null || n < 1024
      ? '${n ?? 0} B/s'
      : n < 1048576
      ? '${(n / 1024).toStringAsFixed(1)} KB/s'
      : '${(n / 1048576).toStringAsFixed(1)} MB/s';
  int port = 17891;
  int get actualPort => running ? status['port'] as int : port;
  bool get lan =>
      running ? status['lan'] == true : status['preferredLan'] == true;
  Future<void> changeLan(bool enabled) async {
    if (working || remote || local == null) return;
    if (enabled) {
      if (!await confirm(
            '允许局域网连接？',
            '同一私网中的设备可使用本机 HTTP 和 SOCKS 代理。此设置会保存，切换网络或自启后仍然有效。请只在可信网络开启。',
            '允许并保存',
          ) ||
          !mounted) {
        return;
      }
    }
    await perform(() async {
      if (enabled &&
          Gateway.mobileHost &&
          await Gateway.platform.invokeMethod('lan') != true) {
        throw Exception('局域网权限未授予，请检查应用权限。');
      }
      if (mounted && !remote) {
        await local!.post('/flowlens/lan', {'enabled': enabled});
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (local == null) {
      return Scaffold(
        body: Center(
          child: booting
              ? const CircularProgressIndicator()
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SelectableText(error),
                    space,
                    FilledButton(
                      onPressed: () {
                        setState(() => booting = true);
                        boot();
                      },
                      child: const Text('重新连接'),
                    ),
                  ],
                ),
        ),
      );
    }
    return quickShortcuts(
      Scaffold(
        key: scaffold,
        drawer: mobile ? Drawer(child: nav()) : null,
        body: SafeArea(
          child: Row(
            children: [
              if (!mobile) ...[
                SizedBox(
                  key: const ValueKey('sidebar'),
                  width: sidebarWidth,
                  child: nav(),
                ),
                edge,
              ],
              Expanded(child: pageContent()),
            ],
          ),
        ),
      ),
    );
  }

  Widget pageContent() {
    final gateway = local!;
    return switch (page) {
      networkHealthPage when !remote => NetworkHealthPage(
        gateway: gateway,
        initialHost: diagnosticHost,
        frame: pageFrame,
      ),
      topologyPage when !remote => TopologyPage(
        gateway: gateway,
        frame: pageFrame,
      ),
      trafficStatsPage when !remote => TrafficStatsPage(
        gateway: gateway,
        frame: pageFrame,
      ),
      nodeHealthPage when !remote => NodeHealthPage(
        gateway: gateway,
        frame: pageFrame,
      ),
      _ => pageFrame(switch (page) {
        dashboardPage => dashboard(),
        0 => traffic(),
        1 => proxyNodes(),
        2 => mihomoProfiles(),
        3 || 4 || 5 => tools(),
        6 => devices(),
        httpsPage when !remote => _HttpsPage(
          gateway: local!,
          running: running,
          capture: capture,
          onCapture: captureMode,
          onChange: () => refresh(force: true),
          confirm: confirm,
          notify: notify,
        ),
        _ => settings(),
      }, const []),
    };
  }

  Widget pageFrame(Widget body, List<Widget> actions) {
    final warning = error.isNotEmpty
        ? error
        : [
            status['warning'],
            status['storageWarning'],
          ].whereType<String>().where((s) => s.isNotEmpty).join('\n');
    return Column(
      children: [
        if (page == dashboardPage && !remote)
          overviewHeader()
        else
          header(actions: actions),
        if (Gateway.windows && !widget.captureOnly) residentBanner(),
        if (page != dashboardPage || remote) divider,
        if (!widget.captureOnly &&
            !remote &&
            availableVersion.isNotEmpty &&
            availableVersion != dismissedVersion)
          Material(
            color: context.fl.accentFill,
            child: Row(
              children: [
                gap,
                Icon(
                  Icons.system_update_alt,
                  color: context.fl.primary,
                  size: 18,
                ),
                gap,
                Expanded(
                  child: Text(
                    '发现新版 $availableVersion',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(
                  onPressed: openUpdatePage,
                  child: const Text('查看更新'),
                ),
                IconButton(
                  tooltip: '本次不再提醒',
                  onPressed: () =>
                      setState(() => dismissedVersion = availableVersion),
                  icon: const Icon(Icons.close, size: 18),
                ),
              ],
            ),
          ),
        if (working) const LinearProgressIndicator(minHeight: 2),
        if (warning.isNotEmpty)
          ListTile(
            leading: Icon(Icons.warning_amber, color: context.fl.danger),
            title: Text(warning, maxLines: 2),
            trailing: remote && !widget.captureOnly
                ? TextButton(onPressed: disconnect, child: const Text('断开'))
                : null,
          ),
        if (widget.captureOnly && paused.isNotEmpty && page != 4)
          Material(
            color: context.fl.dangerFill,
            child: ListTile(
              dense: true,
              title: Text('有 ${paused.length} 条请求等待处理'),
              trailing: const Text('查看断点'),
              onTap: () => selectPage(4),
            ),
          ),
        Expanded(child: body),
      ],
    );
  }
}

Widget empty(IconData icon, String title, String hint, {Widget? action}) =>
    Builder(
      builder: (context) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(17),
                decoration: BoxDecoration(
                  color: context.fl.accentFill,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Icon(icon, color: context.fl.primary, size: 32),
              ),
              space,
              Text(
                title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              space,
              Text(
                hint,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: context.fl.muted,
                  height: 1.6,
                  fontSize: 13,
                ),
              ),
              if (action != null) ...[space, action],
            ],
          ),
        ),
      ),
    );
Widget heading(String text) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 14),
  child: Text(
    text,
    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
  ),
);
Widget box(List<Widget> children) => Builder(
  builder: (context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Material(
      color: context.fl.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: context.fl.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    ),
  ),
);
