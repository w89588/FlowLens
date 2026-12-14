import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

const _source =
    'proxies:\n - {name: demo, type: http, server: example.invalid, port: 443, password: test-secret}\nrules: ["MATCH,DIRECT"]\n';
Uint8List _encode(String s) => Uint8List.fromList(utf8.encode(s));

class _ImportGateway extends Gateway {
  _ImportGateway() : super(Uri.parse('http://127.0.0.1:1'), 'test');
  final commands = <Json>[];
  final entries = <Json>[
    {'id': 'a', 'name': '中文配置', 'history': 0},
  ];
  String active = 'a', revision = 'rev-1', filename = '中文配置.YML';
  String? failure;
  bool cancel = false;

  @override
  Future<ProfileDocument?> pickProfile() async => cancel
      ? null
      : ProfileDocument.decode(filename, _encode('\ufeff$_source'));

  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    switch (path) {
      case '/flowlens/status':
        return {
          'port': 17891,
          'capture': {'mode': 'off'},
          'mode': 'rule',
        };
      case '/flowlens/config':
        return <String, dynamic>{
          'mode': 'rule',
          'subscription': false,
          'overrides': <String>[],
          'ipv6': false,
          'unified-delay': false,
          'tcp-concurrent': false,
          'profileName': entries.firstWhere((x) => x['id'] == active)['name'],
          'revision': 'active-$active',
          'proxies': <Json>[],
          'providers': <Json>[],
          'proxy-groups': <Json>[],
          'rules': ['MATCH,DIRECT'],
          'dns': <String, dynamic>{'enable': false},
        };
      case '/flowlens/nodes':
        return <String, dynamic>{};
      case '/flowlens/library':
        final cmd = body as Json?;
        if (cmd != null) {
          commands.add(cmd);
          if (cmd['action'] == failure) {
            throw Exception('YAML 第 8 行 test-secret file:///private/path');
          }
          switch (cmd['action']) {
            case 'file-check':
              return <String, dynamic>{
                'nodes': 1,
                'groups': 0,
                'rules': 1,
                'providers': 0,
                'mode': 'rule',
              };
            case 'create':
              entries.add({'id': 'b', 'name': cmd['name'], 'history': 0});
              revision = 'rev-2';
            case 'switch':
              active = cmd['id'];
              revision = 'rev-3';
          }
        }
        return <String, dynamic>{
          'revision': revision,
          'entries': List<Json>.of(entries),
          'active': active,
          if (cmd?['action'] == 'create') 'createdID': 'b',
          'applied': cmd?['action'] == 'switch',
        };
      default:
        return <Json>[];
    }
  }
}

Future<_ImportGateway> _start(
  WidgetTester t,
  double width, {
  bool library = false,
}) async {
  t.view.physicalSize = Size(width, 850);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final api = _ImportGateway();
  addTearDown(api.close);
  await t.pumpWidget(
    library
        ? MaterialApp(home: LibraryPage(gateway: api))
        : FlowLensApp(gateway: api),
  );
  await t.pumpAndSettle();
  if (!library) {
    final configCard = find.text('当前配置').first;
    await t.ensureVisible(configCard);
    await t.pumpAndSettle();
    await t.tap(configCard);
    await t.pumpAndSettle();
  }
  return api;
}

Future<void> _press(WidgetTester t, String s) async {
  final f = find.text(s).last;
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

const _name = ValueKey('profile-file-name');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Selected documents require strict UTF-8 and a supported extension', () {
    final d = ProfileDocument.decode(
      r'C:\fixture\中文.YmL',
      _encode('\ufeff$_source'),
    );
    expect(d.name, '中文.YmL');
    expect(d.source, _source);
    expect(d.format, 'yaml');
    expect(
      ProfileDocument.decode('中文.Json', _encode('{"rules":[]}')).format,
      'json',
    );
    for (final bytes in [
      Uint8List(0),
      _encode('\ufeff '),
      Uint8List.fromList([0xc3, 0x28]),
      _encode('a:\u0000'),
      Uint8List(ProfileDocument.maxSize + 1),
    ]) {
      expect(
        () => ProfileDocument.decode('test.yml', bytes),
        throwsFormatException,
      );
    }
    expect(
      () => ProfileDocument.decode('file.yaml.exe', _encode(_source)),
      throwsFormatException,
    );
  });
  test(
    'Worst-case JSON escaping of 8 MiB remains under the core transport limit',
    () {
      final text = '"' * ProfileDocument.maxSize;
      final d = ProfileDocument.decode('配置.yml', _encode(text));
      final size = utf8
          .encode(
            jsonEncode({
              'revision': 'r' * 24,
              'action': 'create',
              'name': '文' * 64,
              'format': 'yaml',
              'yaml': d.source,
            }),
          )
          .length;
      expect(size, lessThan(20 << 20));
      expect(size, greaterThan(16 << 20));
    },
  );
  test('Android platform replies can expose a read-only byte view', () async {
    final api = Gateway(Uri.parse('http://127.0.0.1:1'), 'test');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(api.close);
    addTearDown(
      () => messenger.setMockMessageHandler(Gateway.platform.name, null),
    );
    final codec = Gateway.platform.codec;
    final envelope = codec.encodeSuccessEnvelope({
      'name': '手机.yaml',
      'bytes': _encode('\ufeff$_source'),
    }).asUnmodifiableView();
    final bytes = (codec.decodeEnvelope(envelope) as Map)['bytes'] as Uint8List;
    expect(() => bytes.fillRange(0, bytes.length, 0), throwsUnsupportedError);
    messenger.setMockMessageHandler(
      Gateway.platform.name,
      (message) async => envelope,
    );
    expect((await api.pickProfile())?.source, _source);
  });
  test('Only a local user selection can supply the document, cancellation and errors are safe', () async {
    final api = Gateway(Uri.parse('http://127.0.0.1:1'), 'test');
    final remote = Gateway(
      Uri.parse('https://example.invalid'),
      'test',
      pin: 'test',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(api.close);
    addTearDown(remote.close);
    addTearDown(
      () => messenger.setMockMethodCallHandler(Gateway.platform, null),
    );
    int calls = 0;
    Object? selected;
    messenger.setMockMethodCallHandler(Gateway.platform, (call) async {
      calls++;
      expect(call.method, 'openProfile');
      expect(call.arguments, isNull);
      if (selected is PlatformException) {
        throw selected;
      }
      return selected;
    });
    await expectLater(remote.pickProfile(), throwsStateError);
    expect(calls, 0);
    expect(await api.pickProfile(), isNull);
    selected = {'name': '手机.yaml', 'bytes': _encode('\ufeff$_source')};
    final mobile = await api.pickProfile();
    expect(mobile?.source, _source);
    expect(mobile?.name, '手机.yaml');
    selected = PlatformException(code: 'open', message: 'test-secret');
    await expectLater(
      api.pickProfile(),
      throwsA(
        isA<FormatException>().having(
          (e) => e.toString(),
          'message',
          isNot(contains('test-secret')),
        ),
      ),
    );
    if (Platform.isWindows) {
      final dir = await Directory.systemTemp.createTemp('flowlens-file-test-');
      final file = File('${dir.path}${Platform.pathSeparator}中文文件.yml');
      try {
        await file.writeAsBytes(_encode('\ufeff$_source'));
        selected = file.path;
        final local = await api.pickProfile();
        expect(local?.source, _source);
        expect(local?.name, '中文文件.yml');
      } finally {
        if (await file.exists()) {
          await file.delete();
        }
        await dir.delete();
      }
    }
  });

  testWidgets(
    'Overview previews counts then saves a unique copy; applying is a separate revision-checked action',
    (t) async {
      final api = await _start(t, 1360);
      await _press(t, '导入文件');
      expect(find.textContaining('1 个节点'), findsOneWidget);
      expect(find.textContaining('test-secret'), findsNothing);
      expect(
        t.widget<TextField>(find.byKey(_name)).controller!.text,
        '中文配置 (2)',
      );
      expect(api.commands.single, {
        'action': 'file-check',
        'format': 'yaml',
        'yaml': _source,
        'revision': 'rev-1',
      });
      await t.enterText(find.byKey(_name), '中文配置');
      await _press(t, '校验并保存');
      expect(find.textContaining('已有同名配置'), findsOneWidget);
      expect(api.commands, hasLength(1));
      await t.enterText(find.byKey(_name), '新配置');
      await _press(t, '校验并保存');
      expect(api.active, 'a');
      expect(api.commands.last, {
        'action': 'create',
        'format': 'yaml',
        'yaml': _source,
        'name': '新配置',
        'revision': 'rev-1',
      });
      expect(find.text('已保存新配置'), findsOneWidget);
      await _press(t, '切换并应用');
      expect(api.commands.last, {
        'action': 'switch',
        'revision': 'rev-2',
        'id': 'b',
      });
      expect(api.active, 'b');
      expect(find.text('已保存新配置'), findsNothing);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Narrow overview keeps the unsaved draft across cancellation and save-only import',
    (t) async {
      final api = await _start(t, 360);
      await _press(t, '全局代理');
      expect(find.text('1 项待应用'), findsOneWidget);
      api.cancel = true;
      await _press(t, '导入文件');
      expect(api.commands, isEmpty);
      expect(find.text('导入配置文件'), findsNothing);
      api.cancel = false;
      await _press(t, '导入文件');
      expect(find.text('当前草稿将保留。'), findsOneWidget);
      await _press(t, '校验并保存');
      expect(find.text('切换并应用'), findsNothing);
      await _press(t, '完成');
      expect(find.text('1 项待应用'), findsOneWidget);
      expect(api.active, 'a');
      expect(api.commands.map((x) => x['action']), ['file-check', 'create']);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Entering the library from a dirty overview keeps the draft and failed validation keeps the chosen name',
    (t) async {
      final api = await _start(t, 360);
      await _press(t, '全局代理');
      await _press(t, '配置库');
      await _press(t, '继续');
      await _press(t, '导入文件');
      expect(find.text('当前草稿将保留。'), findsOneWidget);
      await t.enterText(find.byKey(_name), '独立配置');
      api.failure = 'create';
      await _press(t, '校验并保存');
      expect(find.textContaining('第 8 行'), findsOneWidget);
      expect(find.textContaining('test-secret'), findsNothing);
      expect(t.widget<TextField>(find.byKey(_name)).controller!.text, '独立配置');
      expect(api.entries, hasLength(1));
      api.failure = null;
      await _press(t, '校验并保存');
      expect(find.text('切换并应用'), findsNothing);
      await _press(t, '完成');
      expect(find.text('2 份配置'), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('1 项待应用'), findsOneWidget);
      expect(api.active, 'a');
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Library picker redacts errors, retries without a second save, and refreshes the library',
    (t) async {
      final api = await _start(t, 320, library: true);
      api.failure = 'file-check';
      api.filename = 'token=test-secret.yaml';
      await _press(t, '导入文件');
      expect(find.textContaining('第 8 行'), findsOneWidget);
      expect(find.textContaining('test-secret'), findsNothing);
      expect(find.text('校验并保存'), findsNothing);
      api.failure = null;
      await _press(t, '重新选择');
      expect(t.widget<TextField>(find.byKey(_name)).controller!.text, '导入配置');
      await _press(t, '校验并保存');
      api.failure = 'switch';
      await _press(t, '切换并应用');
      expect(find.textContaining('新配置已保留'), findsOneWidget);
      expect(find.textContaining('test-secret'), findsNothing);
      expect(find.textContaining('private/path'), findsNothing);
      expect(find.text('校验并保存'), findsNothing);
      await _press(t, '保留当前配置');
      expect(find.text('2 份配置'), findsOneWidget);
      expect(api.active, 'a');
      expect(api.commands.where((x) => x['action'] == 'create'), hasLength(1));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );
}
