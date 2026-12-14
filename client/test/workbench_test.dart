import 'dart:io';
import 'dart:ui' show PointerDeviceKind;
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class Stub extends Gateway {
  Stub() : super(Uri.parse('http://127.0.0.1:1'), 'test');
  int? markRevision;
  bool starred = true;
  final Json record = {
    'id': 'abcd',
    'seq': 1,
    'request': {'url': 'http://example.test/flow', 'method': 'GET'},
    'response': {'status': 200, 'body': '{"sample":true}'},
  };
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    switch (Uri.parse(path).path) {
      case '/flowlens/status':
        return {
          if (markRevision != null) 'markRevision': markRevision,
          'port': 17891,
          'mode': 'Rule',
          'capture': {'mode': 'scope'},
        };
      case '/flowlens/session-marks':
        if (method == 'POST') {
          final input = body as Json;
          expect(input['ids'], ['abcd']);
          starred = input['starred'];
          markRevision = markRevision! + 1;
        }
        return <String, dynamic>{
          'revision': markRevision,
          'rows': <String, dynamic>{
            'abcd': {'starred': starred, 'color': 'blue'},
          },
        };
      case '/flowlens/filters':
        return <String, dynamic>{};
      case '/flowlens/history':
        return <Json>[
          {
            'id': 1,
            'target': 'example.test:80',
            'chain': ['DIRECT'],
            'flow': 'abcd',
            'process': 'client.exe',
            'rule': 'MATCH',
          },
        ];
      case '/flowlens/nodes':
        return {
          'SELECT': {
            'now': 'DIRECT',
            'all': ['DIRECT', 'Local'],
          },
          'DIRECT': {'type': 'Direct'},
        };
      case '/api/sessions':
        return [record];
      case '/api/sessions/abcd':
        return record;
      default:
        return <Json>[];
    }
  }
}

class _NavigationStub extends Stub {
  final prefs = {'main': false, 'capture': false};
  bool failSave = false;
  final saved = <String>[];

  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    switch (Uri.parse(path).path) {
      case '/flowlens/sidebar':
        if (failSave) throw const FileSystemException();
        final cmd = body as Json;
        saved.add(cmd['window']);
        prefs[cmd['window']] = cmd['collapsed'];
        return <String, dynamic>{};
      case '/flowlens/status':
        return <String, dynamic>{
          'port': 0,
          'mode': 'rule',
          'sidebarCollapsed': prefs['main'],
          'captureSidebarCollapsed': prefs['capture'],
        };
      case '/flowlens/dashboard':
        return <String, dynamic>{'uptime': 0};
      case '/flowlens/insights':
        return <String, dynamic>{
          'enabled': true,
          'today': '2026-12-13',
          'day': '2026-12-13',
          'history': <Json>[],
        };
      case '/flowlens/topology':
        return <String, dynamic>{
          'at': 1700000000000,
          'mode': 'rule',
          'active': 0,
          'upload': 0,
          'download': 0,
          'selected': {},
          'revision': 'nav',
          'nodes': <Json>[
            {'name': 'DIRECT', 'kind': 'Direct'},
          ],
        };
      case '/flowlens/network-health':
        return <String, dynamic>{
          'local': <String, dynamic>{},
          'nodes': <Json>[],
          'resolvers': ['default'],
        };
    }
    return super.read(path, method: method, body: body);
  }
}

// These controls must never touch the host registry, VPN or HTTP client.
class NetworkStub extends Stub {
  final changes = <String>[];
  bool system = false, tun = false;
  bool startup = false, running = false, denied = false;
  int port = 17891;
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    if (path == '/flowlens/status') {
      return {
        'port': running ? port : 0,
        'preferredPort': port,
        'mode': 'rule',
        'system': system,
        'tun': tun,
        'startup': startup,
      };
    }
    if (method == 'POST') {
      final cmd = body as Json;
      changes.add(path);
      switch (path) {
        case '/flowlens/startup':
          startup = cmd['enabled'];
        case '/flowlens/port':
          port = cmd['port'];
        case '/flowlens/start':
          expect(cmd['port'], port);
          running = true;
        case '/flowlens/system':
          system = cmd['enabled'];
        case '/flowlens/tun':
          if (denied) throw Exception('模拟权限不足');
          tun = cmd['enabled'];
        case '/flowlens/entry':
          expect(cmd['mode'], 'manual');
          system = tun = false;
        default:
          fail('Unexpected control request');
      }
      return null;
    }
    return super.read(path, method: method, body: body);
  }
}

void main() {
  testWidgets('Workbench reads MCP session marks and writes back changes', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 880);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final g = Stub()..markRevision = 1;
    await t.pumpWidget(FlowLensApp(gateway: g, captureOnly: true));
    await t.pumpAndSettle();
    await t.tap(find.text('HTTP'));
    await t.pumpAndSettle();
    await t.tap(find.text('http://example.test/flow'));
    await t.pumpAndSettle();
    final button = find.byTooltip('标记');
    expect(
      find.descendant(of: button, matching: find.byIcon(Icons.star)),
      findsOneWidget,
    );
    await t.tap(button);
    await t.pumpAndSettle();
    expect(g.starred, isFalse);
    expect(g.markRevision, 2);
    expect(
      find.descendant(of: button, matching: find.byIcon(Icons.star_border)),
      findsOneWidget,
    );
    await t.pumpWidget(const SizedBox());
  });

  for (final width in [375.0, 780.0, 1280.0]) {
    testWidgets('Local navigation keeps one frame at $width', (t) async {
      t.view.physicalSize = Size(width, 820);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final gateway = _NavigationStub();
      await t.pumpWidget(FlowLensApp(gateway: gateway));
      await t.pumpAndSettle();
      final bar = find.byKey(const ValueKey('sidebar'));
      final drawer = width < 750;
      final original = drawer ? null : t.element(bar);
      for (final item in [
        (topologyPage, TopologyPage, '如何看拓扑'),
        (trafficStatsPage, TrafficStatsPage, '前一天'),
        (nodeHealthPage, NodeHealthPage, '刷新统计'),
        (networkHealthPage, NetworkHealthPage, '刷新本机状态'),
      ]) {
        if (drawer) {
          await t.tap(find.byTooltip('打开导航'));
          await t.pumpAndSettle();
        }
        final target = find.byKey(ValueKey('nav-${item.$1}'));
        await t.ensureVisible(target);
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();
        final content = find.byType(item.$2);
        expect(content, findsOneWidget);
        expect(find.byTooltip(item.$3), findsOneWidget);
        expect(find.byType(Scaffold), findsOneWidget);
        expect(Navigator.canPop(t.element(content)), isFalse);
        expect(find.text('每日流量'), findsNothing);
        if (!drawer) {
          expect(t.element(bar), same(original));
          expect(
            t.getTopLeft(content).dx,
            greaterThanOrEqualTo(t.getTopRight(bar).dx),
          );
        }
        if (item.$1 == nodeHealthPage) {
          expect(find.byTooltip('前一天'), findsNothing);
        }
        expect(t.takeException(), isNull);
      }
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Icon menus keep separate window preferences and tooltips', (
    t,
  ) async {
    t.view.physicalSize = const Size(1280, 850);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final gateway = _NavigationStub();
    Future<void> launch({bool capture = false}) async {
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(FlowLensApp(gateway: gateway, captureOnly: capture));
      await t.pumpAndSettle();
    }

    final toggle = find.byKey(const ValueKey('toggle-sidebar'));
    await launch();
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(find.byTooltip('展开侧栏'), findsOneWidget);
    expect(find.text('节点健康'), findsNothing);
    final node = find.byKey(const ValueKey('nav-12'));
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    await mouse.moveTo(t.getCenter(node));
    await t.pump(const Duration(milliseconds: 500));
    await t.pumpAndSettle();
    expect(find.text('节点健康', findRichText: true), findsOneWidget);
    await mouse.removePointer();
    await t.tap(node);
    await t.pumpAndSettle();
    expect(find.byType(NodeHealthPage), findsOneWidget);
    await launch(capture: true);
    expect(find.text('流量会话'), findsOneWidget);
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(find.byTooltip('流量会话'), findsOneWidget);
    await launch();
    expect(find.byTooltip('展开侧栏'), findsOneWidget);
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(gateway.prefs, {'main': false, 'capture': true});
    await launch(capture: true);
    expect(find.byTooltip('插件'), findsOneWidget);
    gateway.failSave = true;
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(find.byTooltip('展开侧栏'), findsOneWidget);
    expect(find.textContaining('侧栏设置未保存'), findsOneWidget);
    expect(gateway.saved, ['main', 'capture', 'main']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Simulated login startup, port, entry selection and rollback', (
    t,
  ) async {
    t.view.physicalSize = const Size(1320, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final api = NetworkStub();
    await t.pumpWidget(FlowLensApp(gateway: api));
    await t.pumpAndSettle();
    Future<void> click(String label) async {
      final target = find.text(label).last;
      await t.ensureVisible(target);
      await t.pumpAndSettle();
      await t.tap(target);
      await t.pumpAndSettle();
    }

    await click('设置');
    expect(api.changes, isEmpty);
    await click('开机自启');
    expect(api.startup, isTrue);
    await click('开机自启');
    expect(api.startup, isFalse);
    await click('HTTP / SOCKS 端口');
    await t.enterText(find.byType(TextFormField), '17998');
    await click('保存');
    expect(api.port, 17998);
    await click('手动代理');
    await click('系统代理');
    await click('取消');
    expect(api.running, isFalse);
    await click('手动代理');
    await click('系统代理');
    await click('启动并开启');
    expect(api.system, isTrue);
    api.denied = true;
    await click('系统代理');
    await click('虚拟网卡 TUN');
    expect(find.text('模拟权限不足'), findsOneWidget);
    expect(find.text('系统代理'), findsOneWidget);
    api.denied = false;
    await click('系统代理');
    await click('虚拟网卡 TUN');
    expect(find.text('系统代理 + TUN'), findsOneWidget);
    expect(api.tun && api.system, isTrue);
    await click('系统代理 + TUN');
    expect(find.byIcon(Icons.check_box), findsNWidgets(2));
    await click('仅代理端口');
    expect(find.text('手动代理'), findsOneWidget);
    expect(api.changes, [
      '/flowlens/startup',
      '/flowlens/startup',
      '/flowlens/port',
      '/flowlens/start',
      '/flowlens/system',
      '/flowlens/tun',
      '/flowlens/tun',
      '/flowlens/entry',
    ]);
    await t.pumpWidget(const SizedBox());
  }, skip: !Platform.isWindows);
  for (final width in [360.0, 760.0, 1100.0, 1440.0]) {
    testWidgets('Traffic, details and navigation $width', (t) async {
      t.view.physicalSize = Size(width, 860);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(FlowLensApp(gateway: Stub(), captureOnly: true));
      await t.pumpAndSettle();
      expect(find.text('example.test:80'), findsOneWidget);
      await t.tap(find.text('HTTP'));
      await t.pumpAndSettle();
      await t.tap(find.text('http://example.test/flow'));
      await t.pumpAndSettle();
      await t.tap(find.text('响应'));
      await t.pumpAndSettle();
      expect(find.textContaining('sample', findRichText: true), findsWidgets);
      if (width < 1100) {
        Navigator.of(t.element(find.text('响应'))).pop();
        await t.pumpAndSettle();
      }
      for (final i in [3, 4, 5, 8, networkHealthPage, 0]) {
        if (width < 750) {
          await t.tap(find.byTooltip('抓包工具'));
          await t.pumpAndSettle();
        } else {
          expect(find.byKey(const ValueKey('sidebar')), findsOneWidget);
        }
        await t.tap(find.byKey(ValueKey('nav-$i')));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }
      await t.pumpWidget(const SizedBox());
    });
    testWidgets('Main window and network entry $width', (t) async {
      t.view.physicalSize = Size(width, 860);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(FlowLensApp(gateway: Stub()));
      await t.pumpAndSettle();
      expect(find.text('example.test:80'), findsNothing);
      await t.tap(find.text('手动代理'));
      await t.pumpAndSettle();
      expect(find.text('虚拟网卡 TUN'), findsOneWidget);
      await t.tap(find.text('仅代理端口'));
      await t.pumpAndSettle();
      for (final i in [1, 6, 7, 8, 2, 0]) {
        if (width < 750) {
          await t.tap(find.byIcon(Icons.menu).first);
          await t.pumpAndSettle();
        }
        final target = width < 750
            ? find.descendant(
                of: find.byType(Drawer),
                matching: find.text(pages[i]),
              )
            : find.text(pages[i]).first;
        await t.ensureVisible(target);
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();
        expect(find.byType(Drawer).hitTestable(), findsNothing);
        expect(t.takeException(), isNull);
      }
      expect(find.text('example.test:80'), findsOneWidget);
      await t.tap(find.byTooltip('返回主窗口'));
      await t.pumpAndSettle();
      expect(find.text('example.test:80'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
  }
  test('reject non-TLS and unsafe device URLs', () {
    for (final url in [
      'http://10.0.0.2:443',
      'https://user@10.0.0.2:9000',
      'https://10.0.0.2:9000/a',
    ]) {
      expect(
        () => Gateway.paired(
          jsonEncode({'base': url, 'token': '1' * 64, 'sha256': '0' * 64}),
        ),
        throwsFormatException,
      );
    }
  });
}
