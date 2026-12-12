import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:procs/gateway.dart';
import 'package:procs/main.dart';

class _Fixture extends Gateway {
  _Fixture() : super(Uri.parse('http://127.0.0.1:1'), 'test');
  final List<String> changes = [];
  final List<String> rules = ['DOMAIN,example.test,DIRECT', 'MATCH,REJECT'];
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    if (method == 'POST') {
      changes.add('$path $body');
      return <String, dynamic>{};
    }
    final uri = Uri.parse(path);
    final day = uri.queryParameters['day'] ?? '2026-12-13';
    switch (uri.path) {
      case '/procs/rule-hits':
        return <String, dynamic>{
          'revision': 'A',
          'since': 100000,
          'hits': <String, dynamic>{'0': 7},
        };
      case '/procs/status':
        return <String, dynamic>{
          'port': 0,
          'mode': 'rule',
          'capture': {'mode': 'off'},
          'libraryRevision': 'A',
        };
      case '/procs/config':
        return <String, dynamic>{
          'proxies': [],
          'rules': rules,
          'mode': 'rule',
          'revision': 'cfg',
          'dns': <String, dynamic>{},
        };
      case '/procs/library':
        return <String, dynamic>{
          'revision': 'A',
          'active': '1',
          'entries': <Json>[
            {'id': '1', 'name': '已用'},
            {'id': '2', 'name': '备用配置'},
          ],
        };
      case '/procs/nodes':
        return <String, dynamic>{
          '策略': {
            'type': 'Selector',
            'revision': 'node-rev',
            'now': 'DIRECT',
            'all': ['DIRECT', '测试节点'],
          },
        };
      case '/procs/insights':
        final Json volume = {'up': 1024, 'down': 3072};
        return <String, dynamic>{
          'enabled': true,
          'today': '2026-12-13',
          'day': day,
          'selected': day.endsWith('13')
              ? <String, dynamic>{
                  'total': volume,
                  'apps': <String, dynamic>{'Example.exe': volume},
                  'nodes': <String, dynamic>{'测试节点': volume},
                  'hosts': <String, dynamic>{'app.example.test': volume},
                }
              : null,
          'history': <Json>[
            for (final d in ['2026-12-12', '2026-12-13'])
              {
                'day': d,
                'total': volume,
                'probes': <String, dynamic>{
                  '测试节点': <String, dynamic>{'tests': 4, 'ok': 3, 'millis': 360},
                },
              },
          ],
        };
      default:
        return <String, dynamic>{};
    }
  }
}

void main() {
  test('rule conflict checks cover suffix, duplicate, fallback and PASS', () {
    final issues = ruleConflicts([
      'DOMAIN-SUFFIX,example.test,DIRECT',
      'DOMAIN,abc.example.test,REJECT',
      'DOMAIN,notexample.test,DIRECT',
      'DOMAIN,notexample.test,REJECT',
      'MATCH,PASS',
      'DOMAIN,another.test,DIRECT',
      'MATCH,REJECT',
      'DOMAIN,miss.test,DIRECT',
    ]);
    expect(issues.keys, [1, 3, 7]);
  });
  for (final width in [360.0, 1170.0]) {
    testWidgets('daily statistics and node trends $width', (t) async {
      await t.binding.setSurfaceSize(Size(width, 740));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final fixture = _Fixture();
      await t.pumpWidget(MaterialApp(home: InsightsPage(gateway: fixture)));
      await t.pumpAndSettle();
      expect(find.text('Example.exe'), findsOneWidget);
      await t.tap(find.text('域名'));
      await t.pumpAndSettle();
      expect(find.text('app.example.test'), findsOneWidget);
      await t.tap(find.text('节点'));
      await t.pumpAndSettle();
      expect(find.text('测试节点'), findsOneWidget);
      await t.tap(find.byTooltip('前一天'));
      await t.pumpAndSettle();
      expect(find.text('2026-12-12'), findsOneWidget);
      await t.tap(find.text('节点健康').last);
      await t.pumpAndSettle();
      expect(find.text('75.0%'), findsOneWidget);
      expect(find.text('120 ms'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      fixture.close();
    });
  }
  testWidgets('rule hits stay with the original rule after drag', (t) async {
    final gateway = _Fixture();
    await t.pumpWidget(
      MaterialApp(
        home: RuleBoardPage(
          gateway: gateway,
          revision: 'A',
          initial: gateway.rules,
          applied: gateway.rules,
          targets: const ['DIRECT', 'REJECT'],
          sets: const [],
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('7 次'), findsOneWidget);
    final from = t.getCenter(find.byIcon(Icons.drag_indicator).first);
    final gesture = await t.startGesture(from);
    await t.pump();
    for (int i = 0; i < 12; i++) {
      await gesture.moveBy(const Offset(0, 7));
      await t.pump(const Duration(milliseconds: 60));
    }
    await t.pump(const Duration(milliseconds: 400));
    await gesture.up();
    await t.pumpAndSettle();
    expect(find.textContaining('已兜底'), findsOneWidget);
    expect(
      t.getCenter(find.text('7 次')).dy,
      greaterThan(t.getCenter(find.text('0 次')).dy),
    );
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('保留规则编排？'), findsOneWidget);
    await t.tap(find.text('继续编辑'));
    await t.pumpAndSettle();
    expect(find.textContaining('已兜底'), findsOneWidget);
    expect(gateway.changes, isEmpty);
    gateway.close();
  });
  testWidgets(
    'keyboard selects node and confirms revision-bound profile switch',
    (t) async {
      await t.binding.setSurfaceSize(const Size(1200, 850));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final gateway = _Fixture();
      await t.pumpWidget(FlowLensApp(gateway: gateway));
      await t.pumpAndSettle();
      Future<void> shortcut(LogicalKeyboardKey key) async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await t.sendKeyEvent(key);
        await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await t.pumpAndSettle();
      }

      await shortcut(LogicalKeyboardKey.keyN);
      await t.tap(find.text('测试节点').last);
      await t.pumpAndSettle();
      expect(gateway.changes.single, contains('/procs/select'));
      expect(gateway.changes.single, contains('revision: node-rev'));
      await shortcut(LogicalKeyboardKey.keyL);
      await t.tap(find.text('备用配置').last);
      await t.pumpAndSettle();
      expect(gateway.changes.length, 1);
      await t.tap(find.text('切换并应用').last);
      await t.pumpAndSettle();
      expect(gateway.changes.last, contains('revision: A'));
      await t.pumpWidget(const SizedBox());
    },
  );
}
