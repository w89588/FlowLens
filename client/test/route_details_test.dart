import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _G extends Gateway {
  _G() : super(Uri.parse('http://127.0.0.1:1'), 'test');
  final writes = <Json>[];
  Json policy = {};
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    final uri = Uri.parse(path);
    switch (uri.path) {
      case '/flowlens/status':
        return {
          'port': 0,
          'mode': 'rule',
          'capture': {'mode': 'off'},
        };
      case '/flowlens/history':
        return <Json>[
          {
            'id': 7,
            'flow': 'http-id',
            'host': 'example.test',
            'process': 'sample.exe',
            'target': 'example.test:443',
            'rule': 'DomainSuffix example.test',
            'policy': 'Pick',
            'chain': ['Node', 'Pick'],
          },
        ];
      case '/flowlens/filters':
        if (body != null) {
          policy = body as Json;
        }
        return policy;
      case '/flowlens/timing':
        expect(uri.queryParameters['flow'], 'http-id');
        return <String, dynamic>{
          'tls': 25.0,
          'tlsVersion': 'TLS 1.3',
          'ttfb': 4.25,
        };
      case '/flowlens/config':
        if (method == 'POST') {
          writes.add(body as Json);
          return {
            'simulation': {
              'result': 'DIRECT',
              'note': '首条规则命中',
              'matched': 2,
              'applicationCount': 1,
              'chain': ['DIRECT'],
            },
          };
        }
        return {
          'revision': 'old',
          'rules': ['MATCH,Pick'],
          'proxy-groups': [
            {'name': 'Pick'},
          ],
        };
      default:
        return <Json>[];
    }
  }
}

Future<void> tap(WidgetTester t, String text) async {
  final f = find.text(text).first;
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

void main() {
  test('one route connection can carry multiple captured flows', () {
    final recent = mergeChanges(
      [
        {'id': 1, 'flow': 'old'},
      ],
      [
        {'id': 1, 'flow': 'new'},
        {'id': 1, 'flow': 'new', 'rule': 'match'},
      ],
      0,
      route: true,
    );
    expect(recent.map((v) => v['flow']), ['new', 'old']);
    expect(recent.first['rule'], 'match');
    final rows = mergeChanges(
      [
        {'id': 'a', 'seq': 1},
        {'id': 'b', 'seq': 2},
      ],
      [
        {'id': 'b', 'seq': 2, 'changed': true},
        {'id': 'c', 'seq': 3},
      ],
      2,
      route: false,
    );
    expect(rows.map((v) => v['id']), ['c', 'b']);
    expect(rows.last['changed'], true);
    expect(routeReason({'rule': 'MATCH'}), contains('兜底'));
  });
  for (final width in [380.0, 1400.0]) {
    testWidgets('在 $width 下定位当前分流行、反查同一出口，不写入配置', (t) async {
      t.view.physicalSize = Size(width, 760);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final g = _G();
      addTearDown(g.close);
      await t.pumpWidget(FlowLensApp(gateway: g, captureOnly: true));
      await t.pumpAndSettle();
      await tap(t, 'example.test:443');
      await t.tap(find.byTooltip('路由与时序'));
      await t.pumpAndSettle();
      await tap(t, '定位当前规则');
      expect(g.writes.single['checkOnly'], true);
      expect(g.writes.single['sample']['trace'], true);
      expect(find.textContaining('第 1 条'), findsOneWidget);
      expect(
        find.textContaining('MATCH,Pick', findRichText: true),
        findsWidgets,
      );
      await tap(t, '关闭');
      await t.tap(find.byTooltip('路由与时序'));
      await t.pumpAndSettle();
      await tap(t, '反查同一出口');
      expect(
        t.widget<TextField>(find.byType(TextField).first).controller?.text,
        '节点=Node',
      );
      expect(find.text('example.test:443'), findsOneWidget);
      expect(g.writes, hasLength(1));
      await t.pumpWidget(const SizedBox());
    });
    testWidgets(
      'route details preview, cancel, confirm and display-only filter at $width',
      (t) async {
        t.view.physicalSize = Size(width, 820);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetDevicePixelRatio);
        addTearDown(t.view.resetPhysicalSize);
        final g = _G();
        addTearDown(g.close);
        await t.pumpWidget(FlowLensApp(gateway: g, captureOnly: true));
        await t.pumpAndSettle();
        await tap(t, 'example.test:443');
        Future<void> open() async {
          await t.tap(find.byTooltip('路由与时序'));
          await t.pumpAndSettle();
          expect(find.text('4.25 ms'), findsOneWidget);
          expect(find.text('未记录'), findsNWidgets(3));
          expect(find.text('Pick → Node', findRichText: true), findsWidgets);
        }

        await open();
        await tap(t, '模拟域名直连');
        expect(g.writes.single['checkOnly'], true);
        expect(
          g.writes.single['changes']['rules'].first,
          'DOMAIN,example.test,DIRECT',
        );
        expect(find.text('分流模拟'), findsOneWidget);
        await tap(t, '取消');
        expect(g.writes, hasLength(1));
        await open();
        await tap(t, '模拟应用分流');
        await tap(t, 'Pick');
        await tap(t, '应用规则');
        expect(g.writes, hasLength(3));
        expect(g.writes.last['revision'], 'old');
        expect(g.writes.last.containsKey('checkOnly'), false);
        expect(g.writes.last['changes']['rules'], [
          'PROCESS-NAME,sample.exe,Pick',
          'MATCH,Pick',
        ]);
        await open();
        await tap(t, '加入显示策略');
        await tap(t, '加入');
        expect(g.policy['hosts'], ['example.test']);
        await t.pumpWidget(const SizedBox());
        expect(t.takeException(), isNull);
      },
    );
  }
}
