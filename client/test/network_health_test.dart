import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _Local extends Gateway {
  _Local({bool remote = false})
    : super(
        Uri.parse('http://127.0.0.1:1'),
        'mock',
        pin: remote ? 'remote' : '',
      );
  final requests = <Json>[];
  int reads = 0;
  Json? scenes;
  List<String> routes = const [];
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    reads++;
    if (method == 'POST') {
      final b = body as Json;
      requests.add(b);
      if (path.endsWith('?scenes=1') && scenes != null) {
        if (b['action'] == 'bind') {
          scenes!['current'] = 'abcd';
          scenes!['items'] = [
            {
              'id': 'abcd',
              'kind': 'Wi-Fi',
              'manual': true,
              'profile': b['id'],
              'name': 'Travel',
            },
          ];
        }
        if (b['action'] == 'enable') scenes!['enabled'] = true;
        return scenes;
      }
      if (path == '/flowlens/resident') return {};
      return {
        'domain': 'example.com',
        'dns': [
          {
            'resolver': 'default',
            'ms': 20,
            'addresses': ['1.1.1.1'],
          },
          if (b['action'] == 'dns')
            {
              'resolver': 'system',
              'ms': 30,
              'addresses': ['9.9.9.9'],
            },
        ],
        'results': [
          for (final n in b['nodes'])
            {
              'node': n,
              'connect': 12,
              'tls': 32,
              'first': 21,
              'code': 200,
              'total': 65,
              if (b['exit'] == true) ...{'ip': '8.8.8.8', 'region': 'US'},
            },
        ],
      };
    }
    if (path.endsWith('?apps=1')) {
      return {
        'since': 1000,
        'apps': [
          {
            'app': 'browser.exe',
            'active': 2,
            'up': 2048,
            'down': 1024,
            'upload': 5555,
            'download': 2390,
          },
        ],
      };
    }
    return {
      if (scenes != null) 'scenes': scenes,
      'link': {
        'kind': 'Wi-Fi',
        'status': '默认网络可用',
        'changes': 2,
        'waiting': true,
        'attempts': 1,
        'refreshed': 1700000000000,
      },
      'local': {
        'entry': '已停止',
        'port': 17891,
        'listening': false,
        'mode': 'rule',
        'proxy': '已关闭',
        'service': '未安装',
        'adapter': routes.isEmpty ? '未启用' : 'FlowLens · MTU 1500',
        'routes': routes,
        'routeCount': routes.length,
        'routesActual': true,
        'notices': ['端口已占用'],
        'freePort': true,
        'settings': {'stack': 'mixed', 'mtu': 1500, 'exclude': []},
      },
      'resolvers': ['default', 'proxy'],
      'nodes': [
        for (final name in ['DIRECT', 'Edge-A', 'Edge-B'])
          {
            'name': name,
            'kind': 'HTTP',
            'ok': 1,
            'history': [
              {'time': '2026-12-11T15:00:00Z', 'delay': 64},
              {'time': '2026-12-11T16:00:00Z', 'delay': 0},
            ],
          },
      ],
    };
  }
}

Future<_Local> _show(
  WidgetTester t, {
  bool remote = false,
  bool prefill = false,
  double width = 390,
  Json? scenes,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(width, 820);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final api = _Local(remote: remote)..scenes = scenes;
  addTearDown(() => api.client.close(force: true));
  await t.pumpWidget(
    MaterialApp(
      home: NetworkHealthPage(
        gateway: api,
        initialHost: prefill ? 'example.com' : null,
        initialNode: prefill ? 'Edge-A' : null,
      ),
    ),
  );
  await t.pumpAndSettle();
  return api;
}

Future<void> press(WidgetTester t, String text) async {
  final found = find.text(text).first;
  await t.ensureVisible(found);
  await t.pumpAndSettle();
  await t.tap(found);
  await t.pumpAndSettle();
}

void main() {
  testWidgets('scene binding and activation require distinct approvals', (
    t,
  ) async {
    final api = await _show(
      t,
      scenes: {
        'enabled': false,
        'version': 'v1',
        'network': 'n1',
        'kind': 'Wi-Fi',
        'revision': 'r1',
        'active': 'p1',
        'manual': true,
        'items': [],
        'profiles': [
          {'id': 'p1', 'name': 'Main'},
          {'id': 'p2', 'name': 'Travel'},
        ],
      },
    );
    await press(t, '关联当前网络');
    await press(t, 'Travel');
    expect(find.textContaining('每次切换都需确认'), findsOneWidget);
    await press(t, '取消');
    expect(api.requests, isEmpty);
    await press(t, '关联当前网络');
    await press(t, 'Travel');
    await press(t, '确认');
    expect(api.requests.single, {
      'action': 'bind',
      'id': 'p2',
      'network': 'n1',
      'confirm': true,
      'version': 'v1',
      'revision': 'r1',
    });
    expect(find.text('已暂停'), findsOneWidget);
    await press(t, '开启自动切换');
    await press(t, '确认');
    expect(api.requests.last['action'], 'enable');
    expect(find.text('确认本次切换'), findsOneWidget);
    expect(find.text('暂停自动切换'), findsOneWidget);
    expect(find.byTooltip('取消网络关联'), findsOneWidget);
    await applyNetworkScene(api, '');
    expect(api.requests, hasLength(2));
    await applyNetworkScene(api, 'one-time');
    expect(api.requests.last, {
      'action': 'apply',
      'ready': true,
      'ticket': 'one-time',
    });
  });
  testWidgets('scene activation never leaves this device', (t) async {
    final api = await _show(t, remote: true);
    await applyNetworkScene(api, 'secret');
    expect(api.reads, 0);
  });
  testWidgets('cancel startup only cancels this retry schedule', (t) async {
    final api = await _show(t);
    await press(t, '取消本次自动恢复');
    expect(api.requests.single, {'action': 'cancelStartup'});
  });
  testWidgets('health rejects paired devices without any API call', (t) async {
    final api = await _show(t, remote: true);
    expect(api.reads, 0);
    expect(find.text('仅限本机使用'), findsOneWidget);
  });
  testWidgets(
    'entry repair requires confirmation and traffic charts stay local',
    (t) async {
      final api = await _show(t);
      expect(find.text('端口已占用'), findsOneWidget);
      expect(find.textContaining('Wi-Fi'), findsOneWidget);
      expect(find.textContaining('已重试 1 / 4'), findsOneWidget);
      await press(t, '换端口并启动');
      await press(t, '取消');
      expect(api.requests, isEmpty);
      await press(t, '换端口并启动');
      await press(t, '确认操作');
      expect(api.requests.single, {'action': 'freePort', 'confirm': true});
      await press(t, '应用流量');
      expect(find.text('browser.exe'), findsOneWidget);
      expect(find.textContaining('2.0 KB/s'), findsOneWidget);
      await press(t, '节点趋势');
      expect(find.textContaining('可用率 50%'), findsWidgets);
      await press(t, '测试连通性');
      await press(t, '取消');
      expect(api.requests, hasLength(1));
      expect(t.takeException(), isNull);
    },
  );
  for (final width in [360.0, 1100.0]) {
    testWidgets('TUN routes keep scroll and expansion state $width', (t) async {
      final api = await _show(t, width: width);
      await t.drag(find.byType(ListView), const Offset(0, -500));
      await t.pumpAndSettle();

      api.routes = const ['0.0.0.0/1', '128.0.0.0/1'];
      await t.tap(find.byTooltip('刷新本机状态'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      const title = '实际路由  ·  2 条';
      await press(t, title);
      final details = find.text(api.routes.join('\n'));
      expect(details, findsOneWidget);
      final titlePosition = t.getTopLeft(find.text(title));

      await press(t, '节点趋势');
      await press(t, '本机入口');
      expect(t.takeException(), isNull);
      expect(details, findsOneWidget);
      expect(t.getTopLeft(find.text(title)), titlePosition);
      await press(t, title);
      expect(details, findsNothing);
    });
    testWidgets(
      'prefilled health requires explicit consent for each action $width',
      (t) async {
        final api = await _show(t, prefill: true, width: width);
        expect(find.text('example.com'), findsOneWidget);
        expect(api.requests, isEmpty);
        await press(t, '检测站点访问');
        await press(t, '取消');
        expect(api.requests, isEmpty);
        await press(t, '仅比较 DNS');
        await press(t, '开始检测');
        expect(api.requests.single, {
          'action': 'dns',
          'domain': 'example.com',
          'resolver': 'default',
          'nodes': [],
          'exit': false,
          'confirm': true,
        });
        expect(find.textContaining('操作系统解析'), findsOneWidget);
        await press(t, '同时查询出口 IP 和地区');
        await press(t, '检测站点访问');
        expect(find.textContaining('www.cloudflare.com'), findsOneWidget);
        await press(t, '开始检测');
        expect(api.requests.last['nodes'], ['Edge-A']);
        expect(api.requests.last['exit'], isTrue);
        expect(find.textContaining('HTTP 200'), findsOneWidget);
        expect(find.textContaining('8.8.8.8'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }
}
