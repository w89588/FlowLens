import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _SmartMock extends Gateway {
  _SmartMock({bool remote = false})
    : super(Uri.parse('http://127.0.0.1:1'), 'test', pin: remote ? 'pin' : '');
  final writes = <Json>[];
  int reads = 0;
  bool active = false;
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    expect(path.startsWith('/flowlens/smart-routing'), isTrue);
    expect(path.contains('secret'), isFalse);
    if (method == 'POST') {
      final command = Json.from(body! as Map);
      writes.add(command);
      if (command['action'] == 'enable') active = true;
      if (command['action'] == 'pause') active = false;
      return true;
    }
    reads++;
    return <String, dynamic>{
      'groups': <Json>[
        {'id': 'Group', 'name': '测试选路'},
      ],
      'scope': ['a', 'b'],
      'enabled': active,
      'running': true,
      if (active) ...{'auto': true, 'interval': 180, 'pending': 'b'},
      'table': <String, dynamic>{
        'revision': 'rev',
        'group': 'Group',
        'current': 'a',
        'best': 'b',
        'switch': true,
        'currentName': '东京',
        'reason': '当前出口已连续失败',
        'nodes': <Json>[
          {
            'id': 'a',
            'name': '东京',
            'kind': 'Vless',
            'available': false,
            'samples': 4,
            'failures': 2,
            'consecutive': 2,
            'median': 88,
            'score': 238,
          },
          {
            'id': 'b',
            'name': 'https://secret@example.invalid',
            'kind': 'Trojan',
            'available': true,
            'samples': 5,
            'failures': 0,
            'consecutive': 0,
            'median': 29,
            'score': 29,
          },
        ],
      },
    };
  }
}

Future<void> _show(WidgetTester t, _SmartMock api, {double width = 360}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(width, 820);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(() => api.client.close(force: true));
  await t.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(),
      home: SmartRoutingPage(gateway: api),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, String text) async {
  final f = find.text(text).last;
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

void main() {
  for (final w in [320.0, 1260.0]) {
    testWidgets(
      'Smart routing separates consent and supports revocation on $w',
      (t) async {
        final api = _SmartMock();
        await _show(t, api, width: w);
        expect(find.textContaining('secret'), findsNothing);
        await _tap(t, '定时探测');
        await _tap(t, '自动切换出口');
        await _tap(t, '检查范围并授权');
        expect(
          find.textContaining('www.gstatic.com/generate_204'),
          findsOneWidget,
        );
        await _tap(t, '同意定时探测');
        expect(api.writes, isEmpty);
        await _tap(t, '取消');
        expect(api.writes, isEmpty);
        await _tap(t, '检查范围并授权');
        await _tap(t, '同意定时探测');
        await _tap(t, '同意自动切换');
        expect(api.writes.single, {
          'action': 'enable',
          'revision': 'rev',
          'group': 'Group',
          'nodes': ['a', 'b'],
          'interval': 180,
          'confirmSwitch': true,
          'confirmProbe': true,
        });
        expect(find.textContaining('已领先一轮'), findsOneWidget);
        await _tap(t, '暂停并撤销');
        expect(api.writes.last, {'action': 'pause'});
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets(
    'Smart routing manual switch never enables probes and masks labels',
    (t) async {
      final api = _SmartMock();
      await _show(t, api);
      await t.pump(const Duration(seconds: 6));
      expect(api.writes, isEmpty);
      expect(api.reads, greaterThan(1));
      expect(find.textContaining('UDP 丢包率'), findsOneWidget);
      await _tap(t, '探测一次');
      await _tap(t, '取消');
      expect(api.writes, isEmpty);
      await _tap(t, '采用推荐');
      expect(find.textContaining('secret'), findsNothing);
      await _tap(t, '确认切换');
      expect(api.writes.single, {
        'action': 'switch',
        'revision': 'rev',
        'group': 'Group',
        'nodes': ['a', 'b'],
        'target': 'b',
        'confirmSwitch': true,
      });
      await _tap(t, '探测一次');
      await _tap(t, '开始探测');
      expect(api.writes.last['confirmProbe'], isTrue);
      expect(api.writes.last['confirmSwitch'], isNull);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('Smart routing never reads a paired gateway', (t) async {
    final api = _SmartMock(remote: true);
    await _show(t, api);
    expect(api.reads, 0);
    expect(api.writes, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
}
