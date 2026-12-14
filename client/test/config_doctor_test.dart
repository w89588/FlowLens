import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _DraftApi extends Gateway {
  _DraftApi() : super(Uri.parse('http://127.0.0.1:1'), 'test');
  final commands = <Json>[];
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    if (path == '/flowlens/status') {
      return {
        'mode': 'rule',
        'port': 0,
        'capture': {'mode': 'off'},
      };
    }
    if (path == '/flowlens/nodes') return <String, dynamic>{};
    if (path != '/flowlens/config') return <Json>[];
    if (method == 'GET') {
      return <String, dynamic>{
        'mode': 'rule',
        'subscription': true,
        'auto': true,
        'profileName': '办公',
        'revision': 'abc',
        'follow': false,
        'usage': <String, dynamic>{
          'upload': 0,
          'download': 1024,
          'total': 2048,
          'expire': 1700000000,
        },
        'overrides': ['rules'],
        'proxy-groups': <Json>[],
        'rules': ['MATCH,DIRECT'],
        'dns': <String, dynamic>{'enable': false},
      };
    }
    final cmd = body as Json;
    commands.add(cmd);
    if (cmd['inspect'] == true) {
      return {
        'valid': true,
        'issues': <Json>[
          {'row': -1, 'section': 4, 'message': '检查 DNS 配置', 'level': 'info'},
        ],
        'count': 1,
      };
    }
    if (cmd['sample'] != null) {
      return {
        'simulation': <String, dynamic>{
          'result': 'DIRECT',
          'matched': 1,
          'evaluated': 1,
          'chain': ['DIRECT'],
          'note': '第 1 条规则命中。',
          'steps': <Json>[
            {'row': 1, 'kind': 'Match', 'state': '命中'},
          ],
          'before': <String, dynamic>{
            'chain': ['REJECT'],
          },
        },
      };
    }
    throw StateError('unexpected write');
  }
}

void main() {
  for (final width in [360.0, 1200.0]) {
    testWidgets('Draft inspection and simulation are read only at $width', (
      t,
    ) async {
      t.view.physicalSize = Size(width, 840);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final api = _DraftApi();
      await t.pumpWidget(FlowLensApp(gateway: api));
      await t.pumpAndSettle();
      final configCard = find.text('当前配置').first;
      await t.ensureVisible(configCard);
      await t.pumpAndSettle();
      await t.tap(configCard);
      await t.pumpAndSettle();
      Future<void> tap(String text) async {
        final f = find.text(text).last;
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      expect(find.textContaining('剩余 1.00 KiB'), findsOneWidget);
      expect(find.textContaining('已到期'), findsOneWidget);
      await tap('跟随订阅更新');
      await tap('分流模拟');
      await t.enterText(find.byType(TextFormField).first, 'example.test');
      await tap('开始模拟');
      expect(find.textContaining('草稿出口  ·  DIRECT'), findsOneWidget);
      expect(find.textContaining('生效中  ·  REJECT'), findsOneWidget);
      await tap('关闭');
      await tap('配置体检');
      expect(find.text('内核预检通过'), findsOneWidget);
      await tap('检查 DNS 配置');
      expect(api.commands.length, 2);
      for (final cmd in api.commands) {
        expect(cmd['checkOnly'], isTrue);
        expect(cmd['follow'], isTrue);
        expect(cmd['changes'], isEmpty);
        expect(cmd['revision'], 'abc');
      }
      expect(api.commands.first['sample']['trace'], true);
      expect(api.commands.first['sample']['host'], 'example.test');
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }
}
