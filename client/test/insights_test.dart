import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _Fixture extends Gateway {
  _Fixture() : super(Uri.parse('http://127.0.0.1:1'), 'test');
  final List<String> changes = [];
  final List<String> reports = [];
  bool enabled = true, cleared = false;
  final List<String> rules = ['DOMAIN,example.test,DIRECT', 'MATCH,REJECT'];
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    if (method == 'POST') {
      changes.add('$path $body');
      if (path != '/flowlens/insights') return <String, dynamic>{};
      final cmd = body as Json;
      expect(cmd['confirm'], isTrue);
      switch (cmd['action']) {
        case 'clear':
          cleared = true;
        case 'disable':
          enabled = false;
        case 'enable':
          enabled = true;
        default:
          fail('Unexpected insights command: $cmd');
      }
    }
    final uri = Uri.parse(path);
    final day = uri.queryParameters['day'] ?? '2026-12-13';
    switch (uri.path) {
      case '/flowlens/rule-hits':
        return <String, dynamic>{
          'revision': 'A',
          'since': 100000,
          'hits': <String, dynamic>{'0': 7},
        };
      case '/flowlens/status':
        return <String, dynamic>{
          'port': 0,
          'mode': 'rule',
          'capture': {'mode': 'off'},
          'libraryRevision': 'A',
        };
      case '/flowlens/config':
        return <String, dynamic>{
          'proxies': [],
          'rules': rules,
          'mode': 'rule',
          'revision': 'cfg',
          'dns': <String, dynamic>{},
        };
      case '/flowlens/library':
        return <String, dynamic>{
          'revision': 'A',
          'active': '1',
          'entries': <Json>[
            {'id': '1', 'name': '已用'},
            {'id': '2', 'name': '备用配置'},
          ],
        };
      case '/flowlens/nodes':
        return <String, dynamic>{
          '策略': {
            'type': 'Selector',
            'revision': 'node-rev',
            'now': 'DIRECT',
            'all': ['DIRECT', '测试节点'],
          },
        };
      case '/flowlens/insights':
        reports.add(path);
        final Json volume = {'up': 1024, 'down': 3072};
        return <String, dynamic>{
          'enabled': enabled,
          'today': '2026-12-13',
          'day': day,
          'selected': !cleared && day.endsWith('13')
              ? <String, dynamic>{
                  'total': volume,
                  'apps': <String, dynamic>{'Example.exe': volume},
                  'nodes': <String, dynamic>{'测试节点': volume},
                  'hosts': <String, dynamic>{'app.example.test': volume},
                }
              : null,
          'history': <Json>[
            if (!cleared)
              for (final d in ['2026-12-12', '2026-12-13'])
                {
                  'day': d,
                  'total': volume,
                  'probes': <String, dynamic>{
                    '测试节点': <String, dynamic>{
                      'tests': 4,
                      'ok': 3,
                      'millis': 360,
                    },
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
  for (final width in [320.0, 1170.0]) {
    testWidgets('traffic and node health are independent pages at $width', (
      t,
    ) async {
      await t.binding.setSurfaceSize(Size(width, 740));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final fixture = _Fixture();
      addTearDown(fixture.close);
      final traffic = TrafficStatsPage(gateway: fixture);
      await t.pumpWidget(MaterialApp(home: traffic));
      await t.pumpAndSettle();
      expect(find.text('流量统计'), findsOneWidget);
      expect(find.text('每日流量'), findsNothing);
      expect(find.text('节点健康'), findsNothing);
      expect(find.byType(SegmentedButton<bool>), findsNothing);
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
      expect(fixture.reports.last, '/flowlens/insights?day=2026-12-12');
      await t.pumpWidget(MaterialApp(home: NodeHealthPage(gateway: fixture)));
      await t.pumpAndSettle();
      expect(fixture.reports.last, '/flowlens/insights');
      expect(find.text('节点健康'), findsOneWidget);
      expect(find.text('每日流量'), findsNothing);
      expect(find.text('流量统计'), findsNothing);
      expect(find.byTooltip('前一天'), findsNothing);
      expect(find.byType(SegmentedButton<bool>), findsNothing);
      expect(find.text('75.0%'), findsOneWidget);
      expect(find.text('120 ms'), findsOneWidget);
      await t.pumpWidget(MaterialApp(home: traffic));
      await t.pumpAndSettle();
      expect(fixture.reports.last, '/flowlens/insights');
      expect(find.text('Example.exe'), findsOneWidget);
      expect(find.text('120 ms'), findsNothing);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }
  for (final health in [false, true]) {
    final page = health ? 'node health' : 'traffic';
    testWidgets('embedded $page honors panel width and shared controls', (
      t,
    ) async {
      await t.binding.setSurfaceSize(const Size(1170, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final fixture = _Fixture();
      addTearDown(fixture.close);
      Widget frame(Widget body, List<Widget> actions) => Column(
        children: [
          Row(children: actions),
          Expanded(child: body),
        ],
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 280,
              child: health
                  ? NodeHealthPage(gateway: fixture, frame: frame)
                  : TrafficStatsPage(gateway: fixture, frame: frame),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byType(Scaffold), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      expect(find.textContaining('不采集报文'), findsOneWidget);
      expect(find.text(health ? '120 ms' : '点选日期'), findsOneWidget);
      expect(find.byTooltip('清空统计'), findsOneWidget);
      await t.tap(find.byTooltip('刷新统计'));
      await t.pumpAndSettle();
      expect(fixture.reports, ['/flowlens/insights', '/flowlens/insights']);
      await t.tap(find.byType(SwitchListTile));
      await t.pumpAndSettle();
      await t.tap(find.text('暂停'));
      await t.pumpAndSettle();
      expect(fixture.enabled, isFalse);
      expect(find.text('统计已暂停'), findsOneWidget);
      await t.tap(find.byTooltip('清空统计'));
      await t.pumpAndSettle();
      expect(find.textContaining('同时清空本机的流量统计和节点健康记录'), findsOneWidget);
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(fixture.cleared, isFalse);
      await t.tap(find.byTooltip('清空统计'));
      await t.pumpAndSettle();
      await t.tap(find.text('确认清空'));
      await t.pumpAndSettle();
      expect(fixture.cleared, isTrue);
      expect(find.textContaining('已有抓包记录不会导入'), findsOneWidget);
      await t.tap(find.byType(SwitchListTile));
      await t.pumpAndSettle();
      await t.tap(find.text('开启'));
      await t.pumpAndSettle();
      expect(fixture.enabled, isTrue);
      expect(find.text('正在统计'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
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
      expect(gateway.changes.single, contains('/flowlens/select'));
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
