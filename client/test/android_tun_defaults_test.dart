import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

const Json _defaults = {
  'stack': 'gvisor',
  'mtu': 1500,
  'dnsHijack': false,
  'strict': false,
  'exclude': <String>[],
};

class _Network extends Gateway {
  _Network({
    this.android = true,
    this.active = false,
    this.defaults = _defaults,
    this.settings = _defaults,
  }) : super(Uri.parse('http://127.0.0.1:1'), 'test');

  final bool? android;
  final bool active;
  final Json defaults;
  Json settings;
  final writes = <Json>[];

  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    if (path == '/flowlens/geo') return {'config': <String, dynamic>{}};
    expect(path, '/flowlens/network');
    if (method == 'POST') {
      settings = body as Json;
      writes.add(settings);
    }
    return {
      'android': ?android,
      'active': active,
      'defaults': defaults,
      'settings': settings,
    };
  }
}

Future<void> _open(WidgetTester t, _Network api, {double scale = 1}) async {
  t.view.physicalSize = const Size(320, 720);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(api.close);
  await t.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: NetworkOptionsPage(gateway: api),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, String label) async {
  final target = find.text(label);
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

ChoiceChip _chip(WidgetTester t, String label) =>
    t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label));

void main() {
  testWidgets('Android 初次使用突出推荐栈，大字号和横屏保留选择', (t) async {
    final api = _Network();
    await _open(t, api, scale: 1.6);
    expect(_chip(t, 'gVisor · 推荐').selected, isTrue);
    expect(find.textContaining('TCP 连接超时'), findsNothing);
    expect(find.text('严格路由'), findsNothing);
    expect(t.takeException(), isNull);
    t.view.physicalSize = const Size(800, 360);
    await t.pumpAndSettle();
    await _tap(t, '系统');
    expect(find.textContaining('TCP 连接超时'), findsOneWidget);
    await _tap(t, '填入默认值');
    expect(api.writes, isEmpty);
    await _tap(t, '保存参数');
    expect(api.writes, [_defaults]);
    expect(t.takeException(), isNull);
  });

  for (final entry in {'mixed': '混合', 'system': '系统'}.entries) {
    testWidgets('旧版 ${entry.value} 协议栈只在主动保存时切换，保留自定义网络参数', (t) async {
      final previous = {
        ..._defaults,
        'stack': entry.key,
        'mtu': 1380,
        'dnsHijack': true,
        'exclude': ['10.0.0.0/8', 'fd00::/8'],
      };
      final api = _Network(settings: previous);
      await _open(t, api);
      expect(_chip(t, entry.value).selected, isTrue);
      expect(find.textContaining('TCP 连接超时'), findsOneWidget);
      await _tap(t, 'gVisor · 推荐');
      expect(api.writes, isEmpty);
      expect(find.textContaining('TCP 连接超时'), findsNothing);
      await _tap(t, '保存参数');
      expect(api.writes.single, {...previous, 'stack': 'gvisor'});
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('填入默认值和推荐说明均来自内核，启用 TUN 时禁止修改', (t) async {
    final preset = {..._defaults, 'stack': 'mixed', 'mtu': 1400};
    final api = _Network(defaults: preset);
    await _open(t, api);
    expect(find.text('混合 · 推荐'), findsOneWidget);
    expect(find.textContaining('保留 1400'), findsOneWidget);
    await _tap(t, '填入默认值');
    expect(api.writes, isEmpty);
    await _tap(t, '保存参数');
    expect(api.writes.single, preset);
    await t.pumpWidget(const SizedBox());
    final running = _Network(active: true);
    await _open(t, running);
    expect(_chip(t, '混合').onSelected, isNull);
    expect(
      t.widget<TextButton>(find.widgetWithText(TextButton, '填入默认值')).onPressed,
      isNull,
    );
    expect(
      t
          .widget<FilledButton>(find.widgetWithText(FilledButton, '保存参数'))
          .onPressed,
      isNull,
    );
    expect(running.writes, isEmpty);
  });

  testWidgets('旧内核缺少平台字段时使用本机平台，桌面端不显示 Android 提示', (t) async {
    final api = _Network(android: null);
    await _open(t, api);
    expect(
      find.textContaining('推荐'),
      Platform.isAndroid ? findsOneWidget : findsNothing,
    );
    expect(
      find.text('严格路由'),
      Platform.isWindows ? findsOneWidget : findsNothing,
    );
    expect(api.writes, isEmpty);
  });
}
