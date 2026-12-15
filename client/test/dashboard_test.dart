import 'dart:io';

import 'package:flutter/services.dart' show SystemChrome, SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class DashboardEngine extends Gateway {
  DashboardEngine() : super(Uri.parse('http://127.0.0.1:1'), 'test');
  String theme = 'system', mode = 'rule';
  bool lan = false, fail = false, tun = true, system = false, stale = false;
  int port = 17891;
  int reads = 0;
  final calls = <String>[];
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    if (method == 'POST') {
      calls.add(path);
      final args = body as Map;
      switch (path) {
        case '/flowlens/theme':
          theme = args['mode'];
          break;
        case '/flowlens/lan':
          if (fail) throw Exception('原监听范围已恢复');
          lan = args['enabled'];
          break;
        case '/flowlens/mode':
          mode = args['mode'];
          break;
        case '/flowlens/system':
          if (fail) throw Exception('系统代理写入失败');
          system = args['enabled'];
          break;
        case '/flowlens/tun':
          tun = args['enabled'];
          break;
        default:
          throw StateError('unexpected POST $path');
      }
      return <String, dynamic>{};
    }
    if (path == '/flowlens/status') {
      return <String, dynamic>{
        'mode': mode,
        'port': port,
        'preferredPort': 17891,
        'lan': lan,
        'preferredLan': lan,
        'capture': <String, dynamic>{'mode': 'off'},
        'tun': tun,
        'system': system,
        'theme': theme,
        'version': '0.21.5',
        'upload': 238843212,
        'download': 42,
      };
    }
    if (path == '/flowlens/dashboard') {
      reads++;
      if (stale) throw Exception('模拟仪表盘暂时不可用');
      return <String, dynamic>{
        'uptime': 3723,
        'uploadTotal': 123456,
        'downloadTotal': 43210,
        'connections': 10,
        'profile': '开发配置',
        'lanIP': '192.168.100.150',
        'memory': 123456789,
        'groupCount': 2,
        'nodeCount': 67,
        'ruleCount': 500,
        'groups': <Json>[
          {
            'name': '出口',
            'now': 'https://test:secret@invalid.example',
            'type': 'Selector',
          },
        ],
        'recent': <Json>[
          {
            'time': 1772000000000,
            'host': 'sample.test',
            'process': 'demo.exe',
            'inbound': 'TUN',
            'network': 'UDP',
            'rule': 'DomainSuffix',
            'chain': ['DIRECT', 'https://test:secret@invalid.example'],
            'bytes': 2048,
          },
        ],
      };
    }
    return <Json>[];
  }
}

Future<void> start(
  WidgetTester t,
  DashboardEngine engine,
  Size size, {
  double scale = 1,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  await t.pumpWidget(FlowLensApp(gateway: engine));
  await t.pumpAndSettle();
}

Future<void> tap(WidgetTester t, Finder finder) async {
  await t.ensureVisible(finder.first);
  await t.pumpAndSettle();
  await t.tap(finder.first);
  await t.pumpAndSettle();
}

void main() {
  testWidgets('Independent switches preserve the other entry and LAN', (
    t,
  ) async {
    final g = DashboardEngine()..lan = true;
    await start(t, g, const Size(1256, 820));
    Finder toggle(String name) => find.byKey(ValueKey('entry-$name'));
    void check(bool system, bool tun) {
      expect(t.widget<Switch>(toggle('system')).value, system);
      expect(t.widget<Switch>(toggle('tun')).value, tun);
      expect(t.widget<Switch>(toggle('lan')).value, isTrue);
    }

    check(false, true);
    g.fail = true;
    await tap(t, toggle('system'));
    check(false, true);
    g.fail = false;
    await tap(t, toggle('system'));
    check(true, true);
    expect(find.text('系统代理 + TUN'), findsOneWidget);
    await tap(t, toggle('tun'));
    check(true, false);
    await tap(t, toggle('tun'));
    check(true, true);
    await tap(t, toggle('system'));
    check(false, true);
    await tap(t, toggle('tun'));
    check(false, false);
    expect(g.calls, [
      '/flowlens/system',
      '/flowlens/system',
      '/flowlens/tun',
      '/flowlens/tun',
      '/flowlens/system',
      '/flowlens/tun',
    ]);
    await t.pumpWidget(const SizedBox());
  }, skip: !Platform.isWindows);

  testWidgets('Copies live endpoints and suppresses a stale LAN address', (
    t,
  ) async {
    final g = DashboardEngine()..port = 24444;
    final clipboard = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await start(t, g, const Size(1256, 820));
    final local = find.byTooltip('复制本机代理地址');
    final lan = find.byTooltip('复制局域网代理地址');
    expect(lan, findsNothing);
    await tap(t, local);
    g.lan = true;
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    await tap(t, lan);
    expect(clipboard, ['127.0.0.1:24444', '192.168.100.150:24444']);
    g.stale = true;
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(lan, findsNothing);
    g.port = 0;
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(local, findsNothing);
    expect(find.text('sample.test'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  for (final size in [
    const Size(1280, 840),
    const Size(1024, 740),
    const Size(375, 812),
    const Size(812, 375),
    const Size(320, 640),
  ]) {
    testWidgets('Dashboard layout, links and real values $size', (t) async {
      final g = DashboardEngine();
      await start(t, g, size, scale: size.width == 320 ? 2 : 1);
      expect(find.text('仪表盘'), findsWidgets);
      expect(find.text('01:02:03'), findsOneWidget);
      expect(find.text('开发配置'), findsOneWidget);
      expect(find.text('sample.test'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.text('已隐藏敏感名称'), findsOneWidget);
      await tap(t, find.text('sample.test'));
      expect(find.text('连接详情'), findsOneWidget);
      for (final detail in ['TUN', 'UDP', 'demo.exe']) {
        expect(find.text(detail, findRichText: true), findsWidgets);
      }
      expect(find.textContaining('secret', findRichText: true), findsNothing);
      await tap(t, find.text('关闭'));
      expect(g.calls, isEmpty);
      expect(t.takeException(), isNull);
      await tap(t, find.text('全局'));
      expect(g.mode, 'global');
      expect(g.calls, ['/flowlens/mode']);
      await t.pumpWidget(const SizedBox());
    });
  }
  testWidgets(
    'System tracks platform immediately, override wins and returns to system',
    (t) async {
      final g = DashboardEngine();
      addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
      t.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await start(t, g, const Size(1280, 840));
      Brightness brightness() =>
          Theme.of(t.element(find.text('内网 IP'))).brightness;
      expect(brightness(), Brightness.light);
      expect(
        SystemChrome.latestStyle?.systemNavigationBarIconBrightness,
        Brightness.dark,
      );
      t.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await t.pumpAndSettle();
      expect(brightness(), Brightness.dark);
      expect(
        SystemChrome.latestStyle?.systemNavigationBarIconBrightness,
        Brightness.light,
      );
      expect(
        SystemChrome.latestStyle?.systemNavigationBarContrastEnforced,
        isFalse,
      );
      await tap(t, find.byTooltip('外观 · 跟随系统'));
      await tap(t, find.text('浅色'));
      expect(brightness(), Brightness.light);
      expect(g.theme, 'light');
      await tap(t, find.byTooltip('外观 · 浅色'));
      await tap(t, find.text('跟随系统'));
      expect(brightness(), Brightness.dark);
      expect(g.calls, ['/flowlens/theme', '/flowlens/theme']);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'Sharing is independent from TUN and persists only on confirmation',
    (t) async {
      final g = DashboardEngine();
      await start(t, g, const Size(1230, 824));
      final toggle = find.byKey(const ValueKey('entry-lan'));
      await tap(t, toggle);
      await tap(t, find.text('取消'));
      expect(g.calls, isEmpty);
      await tap(t, toggle);
      await tap(t, find.text('允许并保存'));
      expect(t.widget<Switch>(toggle).value, true);
      expect(g.tun, true);
      g.fail = true;
      await tap(t, toggle);
      expect(t.widget<Switch>(toggle).value, true);
      expect(find.text('原监听范围已恢复'), findsOneWidget);
      g.fail = false;
      await tap(t, toggle);
      expect(t.widget<Switch>(toggle).value, false);
      expect(g.tun, true);
      expect(g.calls, List.filled(3, '/flowlens/lan'));
      await tap(t, find.text('设置'));
      final reads = g.reads;
      await t.pump(const Duration(seconds: 4));
      expect(g.reads, reads);
      expect(
        t
            .widget<SwitchListTile>(
              find.widgetWithText(SwitchListTile, '允许局域网连接'),
            )
            .onChanged,
        isNotNull,
      );
      await t.pumpWidget(const SizedBox());
    },
  );
}
