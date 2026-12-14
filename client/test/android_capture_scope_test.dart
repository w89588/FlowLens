import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

const Json _allowed = {
  'enabled': true,
  'mode': 'allow',
  'allow': ['api.example.com', '*.test.example.com'],
};

class _ScopeApi extends Gateway {
  _ScopeApi() : super(Uri.parse('http://127.0.0.1:1'), 'local');
  Json capture = {'mode': 'off'};
  Json https = _allowed;
  final writes = <Json>[];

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
          'https': https,
        };
      case '/flowlens/filters':
        return <String, dynamic>{};
      case '/flowlens/capture':
        writes.add(body as Json);
        capture = body['capture'];
        return null;
      default:
        return <Json>[];
    }
  }
}

Future<void> _tap(WidgetTester t, String label) async {
  final target = find.text(label).last;
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

Future<void> _open(WidgetTester t, _ScopeApi api, {bool android = true}) async {
  t.view.physicalSize = const Size(390, 850);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(api.close);
  await t.pumpWidget(FlowLensApp(gateway: api, captureOnly: true));
  await t.pumpAndSettle();
  await _tap(t, switch (api.capture['mode']) {
    'scope' => api.capture['profileId'] == null ? '指定抓包' : '应用抓包',
    'all' => '全局抓包',
    _ => '未抓包',
  });
  expect(find.text('指定抓包 · 推荐'), android ? findsOneWidget : findsNothing);
  await _tap(t, android ? '指定抓包 · 推荐' : '指定抓包');
  expect(api.writes, isEmpty);
}

List<String?> _fields(WidgetTester t) => t
    .widgetList<TextFormField>(find.byType(TextFormField))
    .map((field) => field.initialValue)
    .toList();

void main() {
  final android = TargetPlatformVariant.only(TargetPlatform.android);
  testWidgets('预填已授权的域名，取消不生效，修改后手动确认才开始', (t) async {
    final api = _ScopeApi();
    await _open(t, api);
    expect(_fields(t), ['', 'api.example.com, *.test.example.com']);
    expect(find.textContaining('已填入 HTTPS 解密白名单'), findsOneWidget);
    await _tap(t, '取消');
    expect(api.writes, isEmpty);
    await _tap(t, '未抓包');
    await _tap(t, '指定抓包 · 推荐');
    await t.enterText(find.byType(TextFormField).last, 'api.example.com');
    await _tap(t, '开始抓包');
    expect(api.writes.single, {
      'capture': {
        'mode': 'scope',
        'apps': <String>[],
        'hosts': ['api.example.com'],
      },
    });
    await t.pumpWidget(const SizedBox());
  }, variant: android);

  for (final entry in <String, Json>{
    '关闭解密': {..._allowed, 'enabled': false},
    '全局解密': {..._allowed, 'mode': 'all'},
    '排除模式': {
      ..._allowed,
      'mode': 'deny',
      'deny': ['skip.example.com'],
    },
    '白名单为空': {..._allowed, 'allow': []},
    '域名中含分隔符': {
      ..._allowed,
      'allow': ['a.example.com,b.example.com'],
    },
  }.entries) {
    testWidgets('${entry.key}时不预填', (t) async {
      final api = _ScopeApi()..https = entry.value;
      await _open(t, api);
      expect(_fields(t), ['', '']);
      expect(find.textContaining('已填入 HTTPS 解密白名单'), findsNothing);
      await t.pumpWidget(const SizedBox());
    }, variant: android);
  }
  for (final entry in <String, Json>{
    '全局抓包': {'mode': 'all'},
    '应用名单': {
      'mode': 'scope',
      'apps': ['demo.app'],
      'profileId': 'p1',
    },
    '仅限应用': {
      'mode': 'scope',
      'apps': ['demo.app'],
    },
    '指定域名': {
      'mode': 'scope',
      'hosts': ['current.example.com'],
    },
    '关闭抓包但有旧设置': {
      'mode': 'off',
      'apps': ['old.app'],
    },
  }.entries) {
    testWidgets('保留${entry.key}的原有范围', (t) async {
      final api = _ScopeApi()..capture = entry.value;
      await _open(t, api);
      expect(_fields(t), [
        (entry.value['apps'] as List?)?.single ?? '',
        (entry.value['hosts'] as List?)?.single ?? '',
      ]);
      await t.pumpWidget(const SizedBox());
    }, variant: android);
  }

  testWidgets('确认前撤销授权后不提交过期表单', (t) async {
    final api = _ScopeApi();
    await _open(t, api);
    api.https = {..._allowed, 'enabled': false};
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    await _tap(t, '开始抓包');
    expect(api.writes, isEmpty);
    expect(find.textContaining('抓包或解密范围已变更'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  }, variant: android);

  testWidgets('Windows 保留原有范围选择器', (t) async {
    final api = _ScopeApi();
    await _open(t, api, android: false);
    expect(_fields(t), ['', '']);
    await t.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
