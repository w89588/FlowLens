import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _TopologyGateway extends Gateway {
  _TopologyGateway({bool paired = false})
    : super(Uri.parse('http://127.0.0.1:1'), 'test', pin: paired ? 'pin' : '');
  final requests = <String>[];
  bool broken = false, closed = false, cycle = false;
  int more = 0;
  Completer<void>? hold;
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    expect(method, 'GET');
    expect(body, isNull);
    requests.add(path);
    if (hold != null) await hold!.future;
    if (broken) throw Exception('https://secret.invalid/');
    return <String, dynamic>{
      'revision': 'Fixture',
      'mode': 'rule',
      'at': 1711234567000,
      'active': closed ? 0 : 2,
      'up': 1024,
      'down': 4096,
      'upload': 1536,
      'download': 6144,
      'ready': requests.length > 1,
      if (path == '/flowlens/topology')
        'nodes': <Json>[
          {'name': '未知', 'kind': 'Unknown'},
          {
            'name': '默认策略',
            'kind': 'Selector',
            'group': true,
            'members': [2, 4, 5, for (int i = 0; i < more; i++) 6 + i],
            'count': 3 + more,
          },
          {
            'name': '区域节点',
            'kind': 'URLTest',
            'group': true,
            'members': [3, 4, if (cycle) 1],
            'count': cycle ? 3 : 2,
          },
          {'name': '東京 🇯🇵', 'kind': 'Vmess'},
          {'name': 'https://user:secret@test.invalid', 'kind': 'Trojan'},
          {
            'name': '均衡',
            'kind': 'LoadBalance',
            'group': true,
            'members': [3, 4],
            'count': 2,
          },
          for (int i = 0; i < more; i++) {'name': '出口 $i', 'kind': 'Vless'},
        ],
      'selected': {'1': 2, '2': cycle ? 1 : 3},
      'paths': <Json>[
        if (!closed)
          {
            'hops': [1, 5, 4],
            'active': 2,
            'upload': 1536,
            'download': 6144,
            'up': 1024,
            'down': 4096,
          },
      ],
    };
  }
}

Future<void> _mount(
  WidgetTester t,
  _TopologyGateway gateway, {
  double width = 360,
  double height = 820,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(width, height);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(() => gateway.client.close(force: true));
  await t.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(),
      home: TopologyPage(gateway: gateway),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _click(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

void main() {
  for (final width in [320.0, 720.0, 1320.0]) {
    testWidgets(
      'Topology separates chosen policy and existing connection on $width',
      (t) async {
        final api = _TopologyGateway();
        await _mount(t, api, width: width);
        expect(find.text('当前选中路径'), findsOneWidget);
        expect(find.text('東京 🇯🇵'), findsWidgets);
        expect(find.textContaining('secret'), findsNothing);
        await _click(t, find.text('活跃路径 1'));
        await _click(t, find.byKey(const ValueKey('flow-1.5.4')));
        expect(find.text('连接实际路径'), findsOneWidget);
        expect(find.text('当前选中路径'), findsOneWidget);
        expect(find.textContaining('secret'), findsNothing);
        expect(find.textContaining('已隐藏敏感名称'), findsWidgets);
        await t.pump(const Duration(milliseconds: 2100));
        await t.pumpAndSettle();
        expect(find.textContaining('当前路径速率  ↑ 1.0 KB/s'), findsOneWidget);
        api.closed = true;
        await t.pump(const Duration(milliseconds: 2100));
        await t.pumpAndSettle();
        expect(api.requests.last, '/flowlens/topology?graph=Fixture');
        expect(find.text('此路径已不在活跃列表'), findsOneWidget);
        await _click(t, find.text('取消高亮'));
        expect(find.text('连接实际路径'), findsNothing);
        await _click(t, find.byTooltip('查看 均衡'));
        expect(find.textContaining('负载均衡按连接选择'), findsOneWidget);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets('Topology is local only, including paired loopback', (t) async {
    final api = _TopologyGateway(paired: true);
    await _mount(t, api);
    await t.pump(const Duration(seconds: 5));
    expect(api.requests, isEmpty);
    expect(find.textContaining('仅可查看本机'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('Large topology is lazy, searchable and cycle safe', (t) async {
    final api = _TopologyGateway()
      ..more = 8000
      ..cycle = true;
    await _mount(t, api, width: 360);
    expect(find.textContaining('出口 ').evaluate().length, lessThan(24));
    await t.enterText(find.byType(TextField), '出口 7999');
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('branch-1.8005')), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets(
    'Topology throttles requests, pauses on background and survives failed refresh',
    (t) async {
      final api = _TopologyGateway();
      await _mount(t, api);
      await _click(t, find.byTooltip('暂停实时刷新'));
      await t.pump(const Duration(seconds: 10));
      expect(api.requests.length, 1);
      api.hold = Completer<void>();
      await _click(t, find.byTooltip('恢复实时刷新'));
      await t.pump(const Duration(seconds: 9));
      expect(api.requests.length, 2);
      api.broken = true;
      api.hold!.complete();
      await t.pumpAndSettle();
      expect(find.textContaining('更新失败'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.text('当前选中路径'), findsOneWidget);
      api.broken = false;
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await t.pump(const Duration(seconds: 15));
      expect(api.requests.length, 2);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(api.requests.length, 3);
      expect(find.text('4.0 KB/s'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 5));
      expect(api.requests.length, 3);
    },
  );
}
