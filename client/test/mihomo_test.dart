import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:procs/gateway.dart';
import 'package:procs/main.dart';

class _ConfigMock extends Gateway {
  _ConfigMock() : super(Uri.parse('http://127.0.0.1:1'), 'test');
  Json active = {
    'mode': 'rule',
    'subscription': true,
    'auto': true,
    'overrides': ['dns'],
    'ipv6': false,
    'unified-delay': false,
    'tcp-concurrent': false,
    'revision': 'rev-A',
    'proxies': <Json>[
      {'name': '测试节点', 'type': 'ss', 'server': 'test.invalid', 'port': 443},
    ],
    'providers': <Json>[
      {'kind': 'proxy', 'name': '示例来源', 'type': 'file', 'interval': 0},
    ],
    'proxy-groups': <Json>[
      {
        'name': '原始策略',
        'originalName': '原始策略',
        'type': 'select',
        'proxies': ['测试节点'],
        'use': [],
      },
    ],
    'rules': ['DOMAIN,local.test,原始策略', 'MATCH,DIRECT'],
    'dns': <String, dynamic>{
      'enable': false,
      'ipv6': false,
      'enhanced-mode': 'redir-host',
      'nameserver': ['system'],
      'default-nameserver': ['1.1.1.1'],
      'proxy-server-nameserver': [],
      'fallback': [],
    },
  };
  String? fail;
  final requests = <Json>[];
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    switch (path) {
      case '/procs/status':
        return {
          'port': 17891,
          'capture': {'mode': 'off'},
          'mode': active['mode'],
        };
      case '/procs/profile':
        return {
          'yaml': 'mode: rule',
          'url': 'https://example.invalid',
          'auto': true,
        };
      case '/procs/nodes':
        return <String, dynamic>{};
      case '/procs/config':
        if (method == 'GET') return active;
        final cmd = body as Json;
        final changes = Json.of(cmd['changes']);
        requests.add({...cmd, 'changes': changes});
        if (fail != null) throw Exception(fail);
        final Json result = {
          ...active,
          ...changes,
          'dns': <String, dynamic>{...active['dns'], ...?changes['dns']},
        };
        if (cmd['checkOnly'] == false) {
          active = {...result, 'revision': 'rev-B'};
        }
        return cmd['checkOnly'] == true ? result : active;
      default:
        return <Json>[];
    }
  }
}

Future<_ConfigMock> _start(
  WidgetTester t,
  double width, {
  _ConfigMock? mock,
}) async {
  t.view.physicalSize = Size(width, 854);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final api = mock ?? _ConfigMock();
  await t.pumpWidget(ProcsApp(gateway: api));
  await t.pumpAndSettle();
  expect(find.text('订阅配置'), findsOneWidget);
  expect(find.text('更新订阅'), findsOneWidget);
  expect(find.text('高级 YAML'), findsOneWidget);
  return api;
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

Future<void> _tab(WidgetTester t, String s) =>
    _tap(t, find.widgetWithText(Tab, s));
Future<void> _press(WidgetTester t, String s) => _tap(t, find.text(s).last);

void main() {
  testWidgets(
    'Quick setup makes an uncommitted draft without replacing existing groups',
    (t) async {
      final api = _ConfigMock();
      api.active['mode'] = 'direct';
      api.active['proxy-groups'].add(<String, dynamic>{
        'name': 'Procs 快速策略',
        'originalName': 'Procs 快速策略',
        'type': 'select',
        'proxies': ['DIRECT'],
        'use': [],
      });
      await _start(t, 360, mock: api);
      await _press(t, '快速配置');
      await _press(t, '取消');
      expect(find.text('查看草稿规则'), findsNothing);
      await _press(t, '快速配置');
      await _press(t, '自动测速');
      await _press(t, '局域网和国内直连');
      await _press(t, '生成草稿');
      expect(api.requests, isEmpty);
      await _press(t, '预检');
      final Json patch = api.requests.single['changes'];
      expect(patch.keys, unorderedEquals(['mode', 'proxy-groups', 'rules']));
      expect(patch['mode'], 'rule');
      final List groups = patch['proxy-groups'];
      expect(groups.length, 3);
      expect(groups[1]['name'], 'Procs 快速策略');
      expect(groups[1]['proxies'], ['DIRECT']);
      expect(groups.last['name'], 'Procs 快速策略 2');
      expect(groups.last['include-all'], true);
      expect(groups.last['type'], 'url-test');
      expect(patch['rules'], contains('GEOSITE,cn,DIRECT'));
      expect(patch['rules'], contains('GEOIP,CN,DIRECT'));
      expect(patch['rules'].last, 'MATCH,Procs 快速策略 2');
      await _press(t, '快速配置');
      await _press(t, '故障转移');
      await _press(t, '仅局域网直连');
      await _press(t, '生成草稿');
      await _press(t, '预检');
      final Json revised = api.requests.last['changes'];
      expect(revised['proxy-groups'].length, 3);
      expect(revised['proxy-groups'].last['type'], 'fallback');
      expect(revised['rules'], isNot(contains('GEOIP,CN,DIRECT')));
      expect(revised['rules'], contains('GEOIP,PRIVATE,DIRECT,no-resolve'));
      expect(api.requests.every((r) => r['checkOnly'] == true), isTrue);
      expect(api.active['mode'], 'direct');
      await _press(t, '应用');
      await _press(t, '取消');
      expect(api.active['mode'], 'direct');
      await _press(t, '应用');
      await _press(t, '确认应用');
      expect(api.active['mode'], 'rule');
      expect(api.active['rules'], revised['rules']);
      expect(api.active['proxy-groups'], revised['proxy-groups']);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'Quick setup prompts for a real node source, not a rule provider',
    (t) async {
      final api = _ConfigMock();
      api.active['proxies'] = <Json>[];
      api.active['providers'] = <Json>[
        {'name': '规则集', 'type': 'http', 'kind': 'rule'},
      ];
      await _start(t, 1440, mock: api);
      await _press(t, '快速配置');
      expect(find.text('先导入代理节点'), findsOneWidget);
      await _press(t, '取消');
      expect(api.requests, isEmpty);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
  for (final width in [360.0, 760.0, 1440.0]) {
    testWidgets('Mihomo preview and scoped changes at $width', (t) async {
      final api = await _start(t, width);
      await _press(t, '全局代理');
      await _tab(t, '节点');
      expect(find.text('测试节点'), findsOneWidget);
      await _tab(t, 'DNS');
      await _press(t, '加密 DNS');
      await _tab(t, '网络');
      await _press(t, 'TCP 并发');
      await _press(t, '预检');
      expect(api.requests.single['checkOnly'], true);
      expect(api.active['mode'], 'rule');
      final Json patch = api.requests.first['changes'];
      expect(patch.keys, unorderedEquals(['mode', 'dns', 'tcp-concurrent']));
      expect(patch['mode'], 'global');
      expect(patch['dns']['enable'], true);
      expect(patch['tcp-concurrent'], true);
      await _press(t, width == 1440 ? '应用修改' : '应用');
      await _press(t, '确认应用');
      expect(api.requests.last['revision'], 'rev-A');
      expect(api.requests.last['checkOnly'], false);
      expect(api.active['mode'], 'global');
      expect(api.active['subscription'], true);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Rename group without overriding the source rule list', (
    t,
  ) async {
    final api = await _start(t, 360);
    await _tab(t, '策略组');
    await _press(t, '原始策略');
    await t.enterText(find.byType(TextFormField).first, '新组名');
    await _press(t, '保存到草稿');
    await _tab(t, '规则');
    expect(find.textContaining('→ 新组名'), findsOneWidget);
    await _press(t, '预检');
    final Json changes = api.requests.single['changes'];
    expect(changes.keys, ['proxy-groups']);
    expect(changes['proxy-groups'][0]['name'], '新组名');
    expect(changes['proxy-groups'][0]['originalName'], '原始策略');
    await _tab(t, 'DNS');
    await _press(t, '主解析服务器');
    await t.enterText(find.byType(TextFormField), '192.0.2.1\n192.0.2.2');
    await _press(t, '保存到草稿');
    await _press(t, '预检');
    expect(api.requests.last['changes']['dns'], {
      'nameserver': ['192.0.2.1', '192.0.2.2'],
    });
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Mihomo choose and order proxy groups, edit and validate rules', (
    t,
  ) async {
    final api = await _start(t, 1440);
    await _tab(t, '策略组');
    await _press(t, '新增策略组');
    await t.enterText(find.byType(TextFormField).first, '主出口');
    await _press(t, '故障转移');
    await _press(t, '选择成员');
    await _press(t, '测试节点');
    await _press(t, 'DIRECT');
    await _press(t, '确定 · 2');
    await _press(t, '选择来源');
    await _press(t, '示例来源');
    await _press(t, '确定 · 1');
    await _press(t, '保存到草稿');
    await _tap(t, find.byTooltip('第 2 项操作'));
    await _press(t, '移至顶部');
    await _tab(t, '规则');
    await _press(t, '新增规则');
    await t.enterText(find.byType(TextFormField).last, 'example.test');
    await _press(t, '使用出口');
    await _press(t, '主出口');
    await _press(t, '保存到草稿');
    await _press(t, '预检');
    final Json changes = api.requests.single['changes'];
    expect(changes['proxy-groups'][0]['name'], '主出口');
    expect(changes['proxy-groups'][0]['type'], 'fallback');
    expect(changes['proxy-groups'][0]['proxies'], ['测试节点', 'DIRECT']);
    expect(changes['proxy-groups'][0]['use'], ['示例来源']);
    expect(changes['rules'], [
      'DOMAIN,local.test,原始策略',
      'DOMAIN-SUFFIX,example.test,主出口',
      'MATCH,DIRECT',
    ]);
    api.fail = 'rules[1] 测试错误';
    await _press(t, '预检');
    await _press(t, '定位');
    expect(find.text('编辑规则'), findsOneWidget);
    expect(find.text('example.test'), findsWidgets);
    await _press(t, '取消');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
