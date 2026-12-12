import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:procs/gateway.dart';
import 'package:procs/main.dart';

class _WorkspaceGateway extends Gateway {
  _WorkspaceGateway() : super(Uri.parse('http://127.0.0.1:1'), 'test');
  final commands = <Json>[];
  bool enabled = false;
  Json filter = {};
  Json message(String id) => {
    'id': id,
    'seq': id == 'one' ? 2 : 1,
    'duration': id == 'one' ? 40 : 85,
    'request': {
      'method': 'GET',
      'url': 'https://$id.test/status',
      'body': '{"fixture":"$id"}',
    },
    'response': {'status': 200, 'size': 200},
  };
  Json get stream => {
    'id': 's1',
    'url': 'https://one.test/events',
    'status': 'open',
    'kind': 'sse',
    'messageCount': 1,
    'messages': <Json>[
      {
        'data': 'test event',
        'direction': 'inbound',
        'timestamp': '2026-01-01',
        'size': 10,
      },
    ],
  };
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    switch (Uri.parse(path).path) {
      case '/procs/status':
        return {
          'port': 17891,
          'mode': 'rule',
          'capture': {'mode': 'all'},
        };
      case '/procs/filters':
        if (method == 'POST') filter = body as Json;
        return filter;
      case '/procs/history':
        return <Json>[
          {
            'id': 1,
            'target': 'one.test:443',
            'flow': 'one',
            'process': 'browser.exe',
          },
        ];
      case '/api/sessions':
        return <Json>[message('one'), message('two')];
      case '/api/sessions/one':
        return message('one');
      case '/api/sessions/two':
        return message('two');
      case '/api/stream-sessions':
        return <Json>[stream];
      case '/api/stream-sessions/s1':
        return stream;
      case '/procs/workspace':
        final r = body as Json?;
        if (r != null) commands.add(r);
        if (r?['action'] == 'enable') enabled = r!['enabled'];
        if (r?['action'] == 'processes') return ['browser.exe'];
        if (r?['action'] == 'list') {
          return <String, dynamic>{
            'rows': <Json>[
              {...message('one'), 'key': 'archive', 'at': 1700000000000},
            ],
            'total': 1,
            'size': 30,
          };
        }
        if (r?['action'] == 'read') return message('one');
        return <String, dynamic>{
          'projects': <Json>[],
          'enabled': enabled,
          'warning': '',
        };
      default:
        return <Json>[];
    }
  }
}

Future<void> _tap(WidgetTester t, Finder target) async {
  await t.ensureVisible(target.first);
  await t.pumpAndSettle();
  await t.tap(target.first);
  await t.pumpAndSettle();
}

Future<void> _press(WidgetTester t, String label) => _tap(t, find.text(label));
Future<_WorkspaceGateway> _open(WidgetTester t, double width) async {
  t.view.physicalSize = Size(width, 860);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  final api = _WorkspaceGateway();
  addTearDown(api.close);
  await t.pumpWidget(ProcsApp(gateway: api, captureOnly: true));
  await t.pumpAndSettle();
  return api;
}

void main() {
  testWidgets('多选、标色、域名分组、耗时对比与 JSON 搜索', (t) async {
    await _open(t, 1400);
    await _press(t, 'HTTP');
    await _press(t, '不分组');
    await _press(t, '域名分组');
    expect(find.text('one.test  ·  1'), findsOneWidget);
    await _press(t, '多选');
    await _press(t, '全选');
    await _tap(t, find.byTooltip('标为蓝色'));
    await _press(t, '对比两条请求');
    expect(find.textContaining('+45 ms'), findsOneWidget);
    expect(find.text('请求/body/fixture'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await _press(t, '完成 (2)');
    await _press(t, 'https://one.test/status');
    await _tap(t, find.byTooltip('查看 JSON 树'));
    await t.enterText(find.byType(TextField).last, 'fixture');
    await t.pumpAndSettle();
    expect(find.text('/body/fixture'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('小屏工作台开启本机存档需要明确同意并可查看流式消息', (t) async {
    final api = await _open(t, 360);
    await _press(t, '本地历史');
    await _tap(t, find.byType(Switch));
    expect(api.enabled, false);
    await _press(t, '开启存档');
    expect(api.enabled, true);
    await _press(t, 'https://one.test/status');
    expect(find.text('JSON 树'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await t.pageBack();
    await t.pumpAndSettle();
    await _press(t, '流式');
    await _press(t, 'https://one.test/events');
    expect(find.text('test event'), findsOneWidget);
    await _tap(t, find.byTooltip('暂停滚动'));
    expect(find.textContaining('已暂停显示'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('选择进程并保存项目方案', (t) async {
    final api = await _open(t, 1300);
    await _press(t, '过滤');
    await _tap(t, find.byTooltip('选择包含进程'));
    await _tap(t, find.widgetWithText(CheckboxListTile, 'browser.exe'));
    await _press(t, '选择 (1)');
    await _press(t, '应用过滤');
    expect(api.filter['apps'], ['browser.exe']);
    await _press(t, '项目方案');
    await _press(t, '保存当前方案');
    await t.enterText(find.byType(TextFormField).last, 'fixture');
    await _press(t, '保存');
    expect(api.commands.last['action'], 'save');
    expect(api.commands.last['filter']['apps'], ['browser.exe']);
    await t.pumpWidget(const SizedBox());
  });
}
