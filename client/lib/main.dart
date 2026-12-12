import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'gateway.dart';
import 'capture_filter.dart';

part 'traffic.dart';
part 'mihomo_trial.dart';
part 'insights.dart';
part 'rule_board.dart';
part 'quick_actions.dart';
part 'controls.dart';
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

part 'appearance.dart';
part 'dashboard.dart';

const mono = TextStyle(
  fontSize: 13,
  height: 1.55,
  fontFamily: 'Consolas',
  fontFamilyFallback: ['monospace', 'Microsoft YaHei UI'],
);
const gap = SizedBox(width: 10), space = SizedBox(height: 12);
const divider = Divider(height: 1);
const edge = VerticalDivider(width: 1);
const pretty = JsonEncoder.withIndent('  ');

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    FlowLensApp(
      captureOnly: Platform.isWindows && args.firstOrNull == 'capture',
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

const httpsPage = 8, dashboardPage = 14;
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
  '/procs/history',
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
  Timer? timer;
  String dismissedVersion = '';
  String get availableVersion => status['appUpdate'] as String? ?? '';
  _UpdateSession? updates;
  Future<void> openUpdatePage() async {
    if (remote || local == null || widget.captureOnly) return;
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
  final filter = TextEditingController();
  int view = 0, page = 0, requestTab = 0, generation = 0;
  int? usb;
  String? adbPath;
  String? serial;
  Json status = {}, detail = {}, nodes = {};
  List<Json> rows = [], routes = [], items = [], paused = [];
  Map<String, Json> routeByFlow = {};
  final Map<String, int> speeds = {};
  final batch = _BatchTest();
  final workspace = _CaptureWorkspace();
  final feed = _LiveChanges();
  final Set<String> stars = {};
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
  }

  Future<void> openSmartRouting() async {
    if (remote || local == null) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => SmartRoutingPage(gateway: local!)),
    );
    if (mounted && !remote) await refresh(force: true);
  }

  Future<void> openTopology() async {
    if (remote || local == null) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => TopologyPage(gateway: local!)),
    );
  }

  Future<void> openNetworkHealth({String? host, String? node}) async {
    if (remote || local == null) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => NetworkHealthPage(
          gateway: local!,
          initialHost: host,
          initialNode: node,
        ),
      ),
    );
  }

  void selectPage(int i) {
    if (i == 0 && !widget.captureOnly) {
      openCapture();
      return;
    }
    if (remote && ![0, 3, 4, 6].contains(i)) {
      notify('请先切回本机');
      return;
    }
    if (i == 11 || i == 12) {
      openInsights(health: i == 12);
      return;
    }
    if (i == 13) {
      quickActions();
      return;
    }
    if (i == 10) {
      openTopology();
      return;
    }
    if (i == 9) {
      openNetworkHealth();
      return;
    }
    setState(() {
      page = i;
      resetView();
    });
    refresh(force: true);
  }

  Future<void> refresh({bool force = false}) async {
    if (!mounted || local == null || refreshing && !force) return;
    final key = generation;
    refreshing = true;
    final g = api;
    try {
      Json current = await g.read('/procs/status');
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
          current = await g.read('/procs/status');
        } finally {
          applyingScene = false;
        }
      }
      if (!mounted || generation != key || g != api) return;
      final appearance = remote
          ? (await local!.read('/procs/status'))['theme']
          : current['theme'];
      if (!mounted || generation != key || g != api) return;
      context.findAncestorStateOfType<_FlowLensAppState>()?.sync(
        appearance as String?,
      );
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
          ? CaptureFilter.fromJson(await local!.read('/procs/filters'))
          : null;
      final breaks = widget.captureOnly
          ? await g.list('/api/breakpoints')
          : <Json>[];
      List<Json>? history, data, resources;
      Json? groups;
      if (page == 0 && (force || feed.reconcile)) {
        history = await g.list('/procs/history');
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
        groups = await g.read('/procs/nodes');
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
  Widget nav() {
    return Material(
      color: context.fl.nav,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 21, 12, 18),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: context.fl.power,
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: const Icon(
                      Icons.waves_rounded,
                      color: Colors.white,
                      size: 23,
                    ),
                  ),
                  gap,
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        'FlowLens',
                        style: TextStyle(
                          color: context.fl.text,
                          fontSize: 21,
                          letterSpacing: -.65,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                children: [
                  for (final i in [
                    if (!remote) ...[dashboardPage, 1, 2, 10, 11, 12],
                    0,
                    if (!remote) ...[httpsPage, 9, 13],
                    6,
                    7,
                  ]) ...[
                    if (i == dashboardPage || i == 0 || i == 6)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(13, 10, 0, 6),
                        child: Text(
                          i == dashboardPage
                              ? '网络'
                              : i == 0
                              ? '调试'
                              : '管理',
                          style: context.fl.compact,
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Material(
                        color: i == page
                            ? context.fl.accentFill
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(9),
                        child: InkWell(
                          onTap: () {
                            if (scaffold.currentState?.isDrawerOpen == true) {
                              Navigator.pop(context);
                            }
                            selectPage(i);
                          },
                          borderRadius: BorderRadius.circular(9),
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: mobile ? 14 : 11,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  icons[i],
                                  size: 19,
                                  color: i == page
                                      ? context.fl.primary
                                      : context.fl.muted,
                                ),
                                gap,
                                Expanded(
                                  child: Text(
                                    pages[i],
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: i == page
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: i == page
                                          ? context.fl.primary
                                          : context.fl.text,
                                    ),
                                  ),
                                ),
                                if (i == 2 &&
                                    !remote &&
                                    status['subscriptionNotice'] != null)
                                  Icon(
                                    Icons.notifications_active_outlined,
                                    size: 14,
                                    color: context.fl.warning,
                                  ),
                                if (i == 7 &&
                                    !remote &&
                                    availableVersion.isNotEmpty)
                                  Icon(
                                    Icons.system_update_alt,
                                    size: 15,
                                    color: context.fl.primary,
                                  ),
                                if (i == 0)
                                  Icon(
                                    Icons.open_in_new,
                                    size: 15,
                                    color: context.fl.muted,
                                  ),
                                if (i == httpsPage &&
                                    !remote &&
                                    status['https']?['enabled'] == true) ...[
                                  Icon(
                                    Icons.circle,
                                    size: 8,
                                    color: capture == 'off' || !running
                                        ? context.fl.muted
                                        : context.fl.primary,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            divider,
            ListTile(
              leading: Icon(
                remote || Platform.isAndroid
                    ? Icons.smartphone
                    : Icons.desktop_windows_outlined,
                color: context.fl.primary,
                size: 20,
              ),
              title: Text(
                remote ? '远程手机' : '本机',
                style: const TextStyle(fontSize: 13),
              ),
              subtitle: Text(
                remote
                    ? '加密连接'
                    : (status['version'] == null
                          ? Platform.operatingSystem
                          : "v${status['version']}"),
                style: context.fl.compact,
              ),
              onTap: () => selectPage(6),
            ),
          ],
        ),
      ),
    );
  }

  String rate(dynamic n) => n == null || n < 1024
      ? '${n ?? 0} B/s'
      : n < 1048576
      ? '${(n / 1024).toStringAsFixed(1)} KB/s'
      : '${(n / 1048576).toStringAsFixed(1)} MB/s';
  int port = 17891;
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
          Platform.isAndroid &&
          await Gateway.platform.invokeMethod('lan') != true) {
        throw Exception('局域网权限未授予，请检查应用权限。');
      }
      if (mounted && !remote) {
        await local!.post('/procs/lan', {'enabled': enabled});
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
    final warning = error.isNotEmpty ? error : status['warning'] ?? '';
    return quickShortcuts(
      Scaffold(
        key: scaffold,
        drawer: mobile && !widget.captureOnly ? Drawer(child: nav()) : null,
        body: SafeArea(
          child: Row(
            children: [
              if (!mobile && !widget.captureOnly) ...[
                SizedBox(width: wide ? 200 : 176, child: nav()),
                edge,
              ],
              Expanded(
                child: Column(
                  children: [
                    if (page == dashboardPage && !remote)
                      overviewHeader()
                    else
                      header(),
                    if (Platform.isWindows && !widget.captureOnly)
                      residentBanner(),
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
                              onPressed: () => setState(
                                () => dismissedVersion = availableVersion,
                              ),
                              icon: const Icon(Icons.close, size: 18),
                            ),
                          ],
                        ),
                      ),
                    if (working) const LinearProgressIndicator(minHeight: 2),
                    if (warning.isNotEmpty)
                      ListTile(
                        leading: Icon(
                          Icons.warning_amber,
                          color: context.fl.danger,
                        ),
                        title: Text(warning, maxLines: 2),
                        trailing: remote && !widget.captureOnly
                            ? TextButton(
                                onPressed: disconnect,
                                child: const Text('断开'),
                              )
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
                    Expanded(
                      child: switch (page) {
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
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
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
