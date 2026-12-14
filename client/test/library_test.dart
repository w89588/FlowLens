import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _LibraryMock extends Gateway {
  _LibraryMock() : super(Uri.parse('http://127.0.0.1:1'), 'fixture');
  final commands = <Json>[];
  bool fail = false;
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    expect(path, '/flowlens/library');
    final r = body as Json?;
    if (r != null) {
      commands.add(r);
      expect(r['revision'], 'rev');
      if (fail) throw Exception('配置校验失败');
      if (r['action'] == 'history') {
        return <String, dynamic>{
          'versions': <Json>[
            {'id': 'old', 'reason': '更新订阅', 'at': 1700000000000},
          ],
        };
      }
      if (r['action'] == 'diff') {
        return <String, dynamic>{
          'rows': <Json>[
            {'field': '节点', 'current': '3 项', 'previous': '2 项'},
          ],
        };
      }
    }
    return <String, dynamic>{
      'revision': 'rev',
      'active': 'a',
      'applied': r?['action'] == 'switch',
      'entries': <Json>[
        {'id': 'a', 'name': '当前配置', 'updated': 1700000000000, 'history': 1},
        {
          'id': 'b',
          'name': '测试来源',
          'updated': 1700000000000,
          'subscription': true,
          'history': 0,
          'auto': true,
          'notice': '订阅将在 2 天内到期',
          'failures': 2,
          'retrying': true,
          'nextRefresh': 1800000000000,
        },
      ],
    };
  }
}

Future<void> press(WidgetTester t, Finder finder) async {
  await t.ensureVisible(finder);
  await t.pumpAndSettle();
  await t.tap(finder);
  await t.pumpAndSettle();
}

Future<_LibraryMock> _start(WidgetTester t, double width) async {
  t.view.physicalSize = Size(width, 880);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final api = _LibraryMock();
  addTearDown(api.close);
  await t.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              final changed = await Navigator.push<bool>(
                context,
                MaterialPageRoute(builder: (_) => LibraryPage(gateway: api)),
              );
              if (context.mounted && changed == true) {
                ScaffoldMessenger.of(context)
                    .showSnackBar(const SnackBar(content: Text('已切换')));
              }
            },
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  await press(t, find.text('打开'));
  return api;
}

void main() {
  testWidgets('配置库小屏切换和校验失败', (t) async {
    final api = await _start(t, 360);
    expect(find.text('订阅将在 2 天内到期'), findsOneWidget);
    expect(find.textContaining('第 2 次重试'), findsOneWidget);
    await press(t, find.text('新增配置'));
    await t.enterText(find.byType(TextField).first, '新的配置');
    await t.enterText(find.byType(TextField).last, 'rules: []');
    api.fail = true;
    await press(t, find.text('校验并保存'));
    expect(find.text('配置校验失败'), findsOneWidget);
    expect(api.commands.last['yaml'], 'rules: []');
    api.fail = false;
    await press(t, find.text('切换'));
    await press(t, find.text('切换并应用'));
    expect(find.text('已切换'), findsOneWidget);
    expect(api.commands.last['id'], 'b');
  });
  testWidgets('配置库历史差异、回滚、合并和更新订阅', (t) async {
    final api = await _start(t, 1120);
    await press(t, find.text('版本历史 (1)'));
    await press(t, find.text('更新订阅前'));
    expect(find.text('当前　3 项'), findsOneWidget);
    await press(t, find.text('回滚至此版本'));
    expect(api.commands.last['snapshot'], 'old');
    await press(t, find.byTooltip('管理 当前配置'));
    await press(t, find.text('合并为新配置'));
    await press(t, find.text('合并并保存'));
    expect(api.commands.last['other'], 'b');
    await press(t, find.text('立即更新'));
    expect(api.commands.last['action'], 'refresh');
    await press(t, find.byType(Switch));
    expect(api.commands.last['auto'], false);
  });
}
