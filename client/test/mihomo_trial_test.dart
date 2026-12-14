import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _TrialMock extends Gateway {
  _TrialMock() : super(Uri.parse('http://127.0.0.1:1'), 'demo');
  Json active = {
    'mode': 'rule',
    'profileId': 'a',
    'subscription': true,
    'profileName': '演示配置',
    'revision': 'a',
    'proxies': <Json>[],
    'providers': <Json>[],
    'proxy-groups': <Json>[],
    'rules': ['MATCH,DIRECT'],
    'dns': <String, dynamic>{},
    'overrides': ['ipv6', 'dns'],
    'ipv6': true,
    'undo': <String, dynamic>{
      'reason': '修改配置',
      'snapshot': 'v1',
      'revision': 'lib',
    },
  };
  final commands = <Json>[];
  Json? previous;
  bool failKeep = false;
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    switch (path) {
      case '/flowlens/status':
        return <String, dynamic>{
          'port': 17891,
          'capture': {'mode': 'off'},
          'mode': active['mode'],
          'trialUntil': active['trialUntil'] ?? 0,
        };
      case '/flowlens/nodes':
        return <String, dynamic>{};
      case '/flowlens/config':
        if (method == 'GET') return active;
        final cmd = body as Json;
        commands.add(cmd);
        if (cmd['compare'] != null) {
          return <String, dynamic>{
            'comparison': [
              for (final _ in cmd['compare'])
                <String, dynamic>{
                  'before': {
                    'chain': ['DIRECT'],
                  },
                  'after': {
                    'chain': ['GLOBAL', '测试出口'],
                  },
                },
            ],
          };
        }
        if (cmd['trialAction'] != null) {
          if (failKeep && cmd['trialAction'] == 'keep') {
            active = previous!;
            throw Exception('无法保存配置');
          }
          if (cmd['trialAction'] == 'keep') {
            active = {...active, 'trialUntil': 0};
          } else {
            active = previous!;
          }
          return active;
        }
        final preview = <String, dynamic>{
          ...active,
          ...?(cmd['changes'] as Json?),
          if (cmd['restore'] != null) 'overrides': ['ipv6'],
        };
        if (cmd['checkOnly'] == true) return preview;
        if (cmd['trialSeconds'] != null) {
          previous = active;
          preview['trialUntil'] = DateTime.now().millisecondsSinceEpoch + 60000;
        }
        active = {...preview, 'revision': 'b'};
        return active;
      case '/flowlens/library':
        commands.add(body as Json);
        return <String, dynamic>{'applied': true};
      default:
        return <Json>[];
    }
  }
}

Future<_TrialMock> _start(WidgetTester t, double width) async {
  t.view.physicalSize = Size(width, 854);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final api = _TrialMock();
  addTearDown(api.close);
  await t.pumpWidget(FlowLensApp(gateway: api));
  await t.pumpAndSettle();
  final configCard = find.text('当前配置').first;
  await t.ensureVisible(configCard);
  await t.pumpAndSettle();
  await t.tap(configCard);
  await t.pumpAndSettle();
  return api;
}

Future<void> _press(WidgetTester t, String text) async {
  final f = find.text(text).last;
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

void main() {
  for (final width in [360.0, 1360.0]) {
    testWidgets(
      'Timed trial preserves a reverted draft and allows commit at $width',
      (t) async {
        final api = await _start(t, width);
        if (find.text('全局代理').evaluate().isEmpty) {
          await t.drag(find.text('快速配置'), const Offset(0, -360));
          await t.pumpAndSettle();
        }
        await _press(t, '全局代理');
        await _press(t, '出口对比');
        await t.enterText(
          find.byType(TextField).last,
          'example.test\n192.0.2.1',
        );
        await _press(t, '开始对比');
        expect(find.textContaining('测试出口'), findsNWidgets(2));
        expect(api.commands.last['checkOnly'], true);
        await _press(t, '关闭');
        for (final step in ['revert', 'failed', 'keep']) {
          api.failKeep = step == 'failed';
          final keep = step != 'revert';
          if (width < 650) {
            await t.tap(find.byTooltip('限时试运行'));
            await t.pumpAndSettle();
          } else {
            await _press(t, '试运行');
          }
          await _press(t, '开始试运行');
          expect(api.commands.last['trialSeconds'], 60);
          expect(find.textContaining('试运行 · 剩余'), findsOneWidget);
          await _press(t, keep ? '保留' : '立即回退');
          expect(api.commands.last['trialAction'], keep ? 'keep' : 'revert');
          expect(api.commands.last['revision'], 'b');
          expect(find.text('立即回退'), findsNothing);
          if (step != 'keep') {
            expect(find.textContaining('待应用'), findsOneWidget);
            // Let the temporary confirmation clear the bottom action bar.
            await t.pump(const Duration(seconds: 5));
            await t.pumpAndSettle();
          }
        }
        expect(api.active['mode'], 'global');
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets(
    'Guide, selected override restore and previous version use existing revisions',
    (t) async {
      final api = await _start(t, 360);
      await _press(t, '配置向导');
      expect(find.textContaining('选择配置来源'), findsOneWidget);
      await _press(t, '关闭');
      await _press(t, '按项还原');
      await _press(t, 'DNS');
      await _press(t, '预检还原');
      expect(api.commands.last['checkOnly'], true);
      expect(api.commands.last['restore'], ['dns']);
      await _press(t, '还原并应用');
      expect(api.active['overrides'], ['ipv6']);
      await _press(t, '回退上一版');
      await _press(t, '回退并应用');
      expect(api.commands.last, {
        'action': 'rollback',
        'revision': 'lib',
        'id': 'a',
        'snapshot': 'v1',
      });
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
}
