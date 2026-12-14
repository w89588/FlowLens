import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _Apps extends Gateway {
  _Apps() : super(Uri.parse('http://127.0.0.1:1'), 'test');
  final writes = <Json>[];
  String? ticket;
  String library = 'R';
  final scenes = <Json>[];
  Json active = {
    'profileId': '1',
    'profileName': '工作',
    'mode': 'rule',
    'revision': 'v1',
    'app-policies': <Json>[],
    'captureApps': ['demo.exe'],
    'rules': ['MATCH,DIRECT'],
    'dns': <String, dynamic>{'enable': false},
    'proxy-groups': <Json>[
      {
        'name': '办公出口',
        'proxies': ['DIRECT'],
        'type': 'select',
        'originalName': '办公出口',
      },
    ],
  };
  Json capture = {'mode': 'off'};
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    switch (Uri.parse(path).path) {
      case '/flowlens/status':
        return <String, dynamic>{
          'port': 17891,
          'mode': 'rule',
          'capture': capture,
          'libraryRevision': library,
          if (ticket != null) 'sceneTicket': ticket,
          'subscriptionNotice': <String, dynamic>{
            'message': '订阅将在 3 天内到期',
            'others': 0,
          },
        };
      case '/flowlens/config':
        if (body == null) return active;
        final cmd = body as Json;
        writes.add(cmd);
        final next = <String, dynamic>{...active, ...(cmd['changes'] as Json)};
        if (cmd['checkOnly'] != true) active = next;
        return next;
      case '/flowlens/capture':
        capture = (body as Json)['capture'];
        writes.add(body);
        return null;
      case '/flowlens/workspace':
        if ((body as Json?)?['action'] == 'processes') return ['demo.exe'];
        return <Json>[];
      case '/flowlens/network-health':
        if (path.endsWith('?scenes=1')) {
          scenes.add(body as Json);
          library = 'R2';
          ticket = null;
          active = {...active, 'revision': 'v2', 'profileName': '已切换场景'};
          return true;
        }
        return <String, dynamic>{
          'apps': <Json>[
            {'app': 'sample.exe'},
            {'app': 'UID 42'},
          ],
        };
      case '/flowlens/filters':
        return <String, dynamic>{};
      default:
        return <Json>[];
    }
  }
}

Future<_Apps> _open(
  WidgetTester t,
  double width, {
  bool capture = false,
}) async {
  t.view.physicalSize = Size(width, 850);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final g = _Apps();
  addTearDown(g.close);
  await t.pumpWidget(FlowLensApp(gateway: g, captureOnly: capture));
  await t.pumpAndSettle();
  if (!capture) {
    final configCard = find.text('当前配置').first;
    await t.ensureVisible(configCard);
    await t.pumpAndSettle();
    await t.tap(configCard);
    await t.pumpAndSettle();
  }
  return g;
}

Future<void> _tap(WidgetTester t, String text) async {
  final f = find.text(text).last;
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    'A scene waits for a dialog and refreshes the active configuration once',
    (t) async {
      final g = await _open(t, 1120);
      await _tap(t, '按应用分流与抓包');
      await _tap(t, '添加应用');
      g.ticket = 'stable-test';
      await t.pump(const Duration(seconds: 3));
      await t.pumpAndSettle();
      expect(g.scenes, isEmpty);
      await _tap(t, '取消');
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      await _tap(t, '概览');
      expect(find.text('已切换场景'), findsOneWidget);
      expect(g.scenes, [
        {'action': 'apply', 'ticket': 'stable-test', 'ready': true},
      ]);
      expect(g.capture['mode'], 'off');
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('A capture window cannot apply pending network scenes', (
    t,
  ) async {
    final g = await _open(t, 490, capture: true);
    g.ticket = 'reserved';
    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
    expect(g.scenes, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
  for (final w in [360.0, 1250.0]) {
    testWidgets(
      'Batch per-application draft is independent of capture and the source at $w',
      (t) async {
        final g = await _open(t, w);
        expect(find.text('订阅将在 3 天内到期'), findsOneWidget);
        await _tap(t, '按应用分流与抓包');
        await _tap(t, '添加应用');
        expect(find.text('UID 42'), findsNothing);
        await _tap(t, 'sample.exe');
        await t.enterText(find.byType(TextFormField).first, 'app.exe,APP.EXE');
        await _tap(t, '直连');
        await _tap(t, '办公出口');
        await _tap(t, '加入抓包名单');
        await _tap(t, '保存到草稿');
        expect(g.writes, isEmpty);
        expect(find.text('app.exe'), findsOneWidget);
        g.ticket = 'do-not-apply';
        await t.pump(const Duration(seconds: 3));
        await t.pumpAndSettle();
        expect(g.scenes, isEmpty);
        await _tap(t, '预检');
        expect(g.writes.single['checkOnly'], true);
        expect((g.writes.first['changes'] as Json).keys, ['app-policies']);
        final rows = g.writes.first['changes']['app-policies'] as List;
        expect(rows.length, 2);
        for (final r in rows) {
          expect(r['capture'], true);
          expect(r['target'], '办公出口');
        }
        expect(g.capture['mode'], 'off');
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets(
    'Capture uses the displayed profile snapshot only after consent',
    (t) async {
      final g = await _open(t, 390, capture: true);
      await _tap(t, '未抓包');
      await _tap(t, '按应用名单抓包');
      expect(find.textContaining('demo.exe'), findsOneWidget);
      await _tap(t, '取消');
      expect(g.writes, isEmpty);
      await _tap(t, '未抓包');
      await _tap(t, '按应用名单抓包');
      await _tap(t, '开始抓包');
      expect(g.writes.single, {
        'capture': {
          'mode': 'scope',
          'profileId': '1',
          'apps': ['demo.exe'],
        },
      });
      expect(find.text('应用抓包'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );
}
