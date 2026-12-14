import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _CaptureGateway extends Gateway {
  _CaptureGateway() : super(Uri.parse('http://127.0.0.1:1'), 'test');
  Json rules = {};
  bool failRead = false;
  List<String>? exported;
  int writes = 0;
  Json? sent;
  List<String> opened = [];
  Completer<Json>? delayed;
  Json record(String name) => {
    'id': name,
    'seq': name == 'api' ? 2 : 1,
    'request': {
      'url': 'https://$name.test/feed',
      'method': 'GET',
      'headers': {'test': 'private-$name'},
    },
    'response': {'status': name == 'api' ? 200 : 404},
  };

  @override
  Future<String> save({required bool har, List<String>? sessionIds}) async {
    exported = sessionIds;
    return 'test.har';
  }

  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    const hosts = ['api', 'other'];
    switch (Uri.parse(path).path) {
      case '/flowlens/status':
        return {
          'port': 17891,
          'mode': 'Rule',
          'capture': {'mode': 'all'},
        };
      case '/flowlens/filters':
        if (method == 'POST') {
          writes++;
          rules = body as Json;
          failRead = false;
        }
        if (failRead) throw const FormatException('策略不可读取');
        return rules;
      case '/flowlens/history':
        return <Json>[
          for (final name in hosts)
            {
              'id': name == 'api' ? 1 : 2,
              'target': '$name.test:443',
              'process': '$name.exe',
              'flow': name,
              'chain': ['DIRECT'],
            },
        ];
      case '/api/sessions':
        return <Json>[for (final name in hosts) record(name)];
      case '/api/sessions/api/compose':
        return {'method': 'GET', 'url': 'https://api.test/feed'};
      case '/api/compose':
        sent = body as Json;
        return <String, dynamic>{};
      case '/api/websocket-sessions':
        return <Json>[
          for (final name in hosts)
            {'id': name, 'url': 'wss://$name.test/feed', 'status': 'open'},
        ];
      case '/api/stream-sessions':
        return <Json>[
          for (final name in hosts)
            {
              'id': name,
              'url': 'https://$name.test/stream',
              'method': 'POST',
              'statusCode': 200,
              'kind': 'grpc',
            },
        ];
      case '/api/sessions/api':
      case '/api/sessions/other':
        final id = path.split('/').last;
        opened.add(id);
        if (delayed != null) return delayed!.future;
        return record(id);
      default:
        return <Json>[];
    }
  }
}

Future<_CaptureGateway> _open(WidgetTester t, double width) async {
  t.view.physicalSize = Size(width, 820);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  final g = _CaptureGateway();
  addTearDown(g.close);
  await t.pumpWidget(FlowLensApp(gateway: g, captureOnly: true));
  await t.pumpAndSettle();
  return g;
}

Future<void> tap(WidgetTester t, String s) async {
  final target = find.text(s).first;
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

Future<void> refresh(WidgetTester t) async {
  await t.pump(const Duration(milliseconds: 1600));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('收紧过滤会关闭独立 JSON 树，不能保留已排除报文', (t) async {
    final g = await _open(t, 1400);
    await tap(t, 'HTTP');
    await tap(t, 'https://api.test/feed');
    await t.tap(find.byTooltip('查看 JSON 树'));
    await t.pumpAndSettle();
    expect(
      find.text('https://api.test/feed', findRichText: true),
      findsWidgets,
    );
    g.rules = {
      'excludeHosts': ['api.test'],
    };
    await refresh(t);
    expect(
      find.textContaining('private-api', findRichText: true),
      findsNothing,
    );
    expect(
      find.text('https://api.test/feed', findRichText: true),
      findsNothing,
    );
    expect(find.text('https://other.test/feed'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('桌面详情加宽后能切回应用栏，保留选中的请求', (t) async {
    await _open(t, 1350);
    await tap(t, 'HTTP');
    await tap(t, 'https://api.test/feed');
    expect(find.text('所有应用'), findsOneWidget);
    await t.tap(find.byTooltip('放大详情'));
    await t.pumpAndSettle();
    expect(find.text('所有应用'), findsNothing);
    expect(find.byTooltip('筛选应用'), findsOneWidget);
    expect(
      find.textContaining('private-api', findRichText: true),
      findsWidgets,
    );
    await t.tap(find.byTooltip('还原详情宽度'));
    await t.pumpAndSettle();
    expect(find.text('所有应用'), findsOneWidget);
    expect(
      find.textContaining('private-api', findRichText: true),
      findsWidgets,
    );
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('桌面侧栏占用宽度后优先保留请求和详情两栏', (t) async {
    await _open(t, 1100);
    expect(find.text('所有应用'), findsNothing);
    expect(find.byTooltip('筛选应用'), findsOneWidget);
    await tap(t, 'HTTP');
    await tap(t, 'https://api.test/feed');
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('并排查看'), findsOneWidget);
    await t.tap(find.byTooltip('放大详情'));
    await t.pumpAndSettle();
    // After accounting for the sidebar, 43% of the content area remains
    // available for the request list even with the details enlarged.
    final start = t.getTopLeft(find.byType(TextField).first).dx;
    final target = t.getTopLeft(find.text('https://api.test/feed').last).dx;
    expect(target - start, greaterThan(360));
    expect(
      find.textContaining('private-api', findRichText: true),
      findsWidgets,
    );
    await t.tap(find.byTooltip('还原详情宽度'));
    await t.pumpAndSettle();
    t.view.physicalSize = const Size(1200, 820);
    await t.pumpAndSettle();
    expect(find.text('所有应用'), findsNothing);
    await t.tap(find.byTooltip('收起侧栏'));
    await t.pumpAndSettle();
    expect(find.text('所有应用'), findsOneWidget);
    await t.tap(find.byTooltip('展开侧栏'));
    await t.pumpAndSettle();
    expect(find.text('所有应用'), findsNothing);
    expect(
      find.textContaining('private-api', findRichText: true),
      findsWidgets,
    );
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('窄桌面从连接跳转关联请求时只打开一层详情', (t) async {
    await _open(t, 960);
    expect(find.byTooltip('放大详情'), findsNothing);
    expect(find.byTooltip('筛选应用'), findsOneWidget);
    await tap(t, 'api.test:443');
    await tap(t, '查看关联请求');
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('报文预览'), findsOneWidget);
    expect(
      find.textContaining('private-api', findRichText: true),
      findsWidgets,
    );
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('https://api.test/feed'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  for (final (width, sheet) in [(960.0, true), (1040.0, false)]) {
    testWidgets('编辑重发后只关闭详情，保留抓包工作台 $width', (t) async {
      t.view.physicalSize = Size(width, 820);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final api = _CaptureGateway();
      addTearDown(api.close);
      await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('主窗口'))));
      final nav = t.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        nav.push<void>(
          MaterialPageRoute(
            builder: (_) => Workbench(captureOnly: true, gateway: api),
          ),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, 'HTTP');
      await tap(t, 'https://api.test/feed');
      expect(find.byType(BottomSheet), sheet ? findsOneWidget : findsNothing);
      await tap(t, '编辑重发');
      expect(api.sent, isNull);
      await tap(t, '发送');
      expect(api.sent?['fromId'], 'api');
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('主窗口'), findsNothing);
      expect(find.text('https://api.test/feed'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('横屏详情与路由面板在过滤收紧时关闭或遮蔽', (t) async {
    final g = await _open(t, 720);
    t.view.physicalSize = const Size(720, 380);
    await t.pumpAndSettle();
    await tap(t, 'HTTP');
    await tap(t, 'https://api.test/feed');
    await t.tap(find.byTooltip('路由与时序'));
    await t.pumpAndSettle();
    expect(find.text('最终出口'), findsOneWidget);
    g.rules = {
      'excludeHosts': ['api.test'],
    };
    await refresh(t);
    expect(find.text('最终出口'), findsNothing);
    expect(
      find.textContaining('private-api', findRichText: true),
      findsNothing,
    );
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  for (final width in [360.0, 780.0, 1440.0]) {
    testWidgets('filter, reopen and clear $width', (t) async {
      final g = await _open(t, width);
      expect(find.text('other.test:443'), findsOneWidget);
      await tap(t, '过滤');
      final field = find.byKey(const ValueKey('capture-filter-hosts'));
      await t.ensureVisible(field);
      await t.enterText(field, 'api.test');
      await tap(t, '应用过滤');
      expect(g.writes, 1);
      expect(g.rules['hosts'], ['api.test']);
      expect(find.text('api.test:443'), findsOneWidget);
      expect(find.text('other.test:443'), findsNothing);
      expect(find.text('other.exe'), findsNothing);
      await tap(t, 'HTTP');
      expect(find.text('https://api.test/feed'), findsOneWidget);
      expect(find.text('https://other.test/feed'), findsNothing);
      await tap(t, 'WebSocket');
      expect(find.text('wss://api.test/feed'), findsOneWidget);
      expect(find.text('wss://other.test/feed'), findsNothing);
      await tap(t, '流式');
      expect(find.text('https://api.test/stream'), findsOneWidget);
      expect(find.text('https://other.test/stream'), findsNothing);
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(FlowLensApp(gateway: g, captureOnly: true));
      await t.pumpAndSettle();
      expect(find.text('other.test:443'), findsNothing);
      await tap(t, '清空过滤');
      expect(g.writes, 2);
      expect(find.text('other.test:443'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final width in [360.0, 1440.0]) {
    testWidgets('policy change removes selected details and stars $width', (
      t,
    ) async {
      final g = await _open(t, width);
      await tap(t, 'HTTP');
      await tap(t, 'https://api.test/feed');
      expect(
        find.textContaining('private-api', findRichText: true),
        findsWidgets,
      );
      await t.tap(find.byTooltip('标记'));
      await t.pumpAndSettle();
      g.rules = {
        'excludeHosts': ['api.test'],
      };
      await refresh(t);
      expect(
        find.textContaining('private-api', findRichText: true),
        findsNothing,
      );
      expect(find.text('https://api.test/feed'), findsNothing);
      await tap(t, '已标记');
      expect(find.text('https://api.test/feed'), findsNothing);
      expect(find.text('https://other.test/feed'), findsNothing);
      await tap(t, '清空过滤');
      expect(find.text('https://api.test/feed'), findsOneWidget);
      await tap(t, 'https://api.test/feed');
      await t.tap(find.byTooltip('标记'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('private-api', findRichText: true),
        findsNothing,
      );
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
    'misses never bypass through linked flows, search, stale details or export',
    (t) async {
      final g = await _open(t, 1440);
      g.rules = {
        'hosts': ['api.test'],
      };
      await refresh(t);
      await tap(t, 'api.test:443');
      g.rules = {
        'hosts': ['other.test'],
      };
      await tap(t, '查看关联请求');
      expect(g.opened, isEmpty);
      expect(find.text('https://api.test/feed'), findsNothing);
      final delayed = g.delayed = Completer<Json>();
      await tap(t, 'https://other.test/feed');
      await t.enterText(find.byType(TextField), 'missing');
      delayed.complete(g.record('other'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('private-other', findRichText: true),
        findsNothing,
      );
      await t.tap(find.byTooltip('清除搜索'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('HAR 文件'));
      await t.pumpAndSettle();
      await tap(t, '导出匹配的 HTTP 会话');
      await tap(t, '导出');
      expect(g.exported, ['other']);
      g.failRead = true;
      await refresh(t);
      expect(find.text('https://other.test/feed'), findsNothing);
      expect(find.text('过滤策略未加载'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );
}
