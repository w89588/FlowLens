import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:procs/gateway.dart';
import 'package:procs/main.dart';

class _LiveGateway extends Gateway {
  _LiveGateway() : super(Uri.parse('http://127.0.0.1:1'), 'test');
  final sockets = <StreamController<Json>>[];
  final requests = <String>[];
  Json filters = {};
  List<Json> history = [];
  List<Json> requestsHTTP = [];
  List<Json> secondPage = [];
  Json? delta;
  String? cursor;
  List<Json> streams = [];
  Completer<Json>? delay;
  bool closed = false;

  @override
  Stream<Json> liveEvents() {
    final channel = StreamController<Json>(sync: true);
    sockets.add(channel);
    return channel.stream;
  }

  void emit(String kind, [Json? row]) =>
      sockets.last.add({'kind': kind, 'row': ?row});

  Json stream(int n) => {
    'id': 's',
    'seq': 9,
    'kind': 'sse',
    'url': 'https://allowed.test/stream',
    'status': 'open',
    'messageCount': n,
    'messages': <Json>[
      {'data': 'message $n', 'size': 12, 'direction': 'inbound'},
    ],
  };
  Json http(String host) => {
    'id': 'f',
    'seq': 11,
    'request': {
      'url': 'https://$host/view',
      'method': 'GET',
      'body': 'visible only for $host',
    },
    'response': {'status': 200},
  };
  Json route({bool tls = false}) => {
    'id': 11,
    'target': 'allowed.test:443',
    'process': 'fixture.exe',
    'chain': ['DIRECT'],
    'rule': 'MATCH',
    if (tls) 'tls': 'fixture-tls',
  };

  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    final endpoint = Uri.parse(path).path;
    requests.add(endpoint);
    switch (endpoint) {
      case '/procs/status':
        return <String, dynamic>{
          'port': 17891,
          'capture': {'mode': 'all'},
          'mode': 'rule',
          'changes': true,
          'timeline': delta != null,
        };
      case '/procs/config':
        return <String, dynamic>{
          'revision': 'rev',
          'mode': 'rule',
          'subscription': false,
          'dns': <String, dynamic>{},
          'rules': <String>[],
        };
      case '/procs/report':
        return <String, dynamic>{
          'version': '0.8.0',
          'os': 'windows',
          'architecture': 'amd64',
          'generatedAt': 1770000000000,
          'running': true,
          'events': <Json>[],
        };
      case '/procs/filters':
        return filters;
      case '/procs/history':
        return [...history];
      case '/api/sessions':
        if (Uri.parse(path).queryParameters['page'] == '2') {
          return [...secondPage];
        }
        return [...requestsHTTP];
      case '/procs/timeline':
        cursor = Uri.parse(path).queryParameters['after'];
        return delta;
      case '/api/sessions/f':
        return requestsHTTP.single;
      case '/api/stream-sessions':
        return [...streams];
      case '/api/stream-sessions/s':
        if (delay != null) {
          final current = delay!;
          delay = null;
          return current.future;
        }
        return streams.single;
      default:
        return <Json>[];
    }
  }

  @override
  void close() {
    closed = true;
    for (final channel in sockets) {
      unawaited(channel.close());
    }
    super.close();
  }
}

Future<void> _drain(WidgetTester t) async {
  await t.pump(const Duration(milliseconds: 210));
  await t.pumpAndSettle();
}

Future<_LiveGateway> _start(WidgetTester t, {bool only = true}) async {
  t.view.physicalSize = const Size(1420, 880);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final api = _LiveGateway();
  addTearDown(api.close);
  await t.pumpWidget(FlowLensApp(gateway: api, captureOnly: only));
  await t.pumpAndSettle();
  if (only) {
    api.emit('ready');
    await _drain(t);
  }
  return api;
}

Future<void> _tap(WidgetTester t, String label) async {
  final f = find.text(label).first;
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

void main() {
  test('分流按最终出口判定，连接超时与策略拒绝分开', () {
    expect(
      routeDisposition({
        'chain': ['DIRECT', '选择'],
      }),
      '直连',
    );
    expect(
      routeDisposition({
        'chain': ['出口', '自动', '选择'],
      }),
      '代理',
    );
    expect(routeDisposition({'error': 'dial timeout'}), '失败');
    expect(routeDisposition({'error': 'REJECT'}), '拒绝');
    expect(routeDisposition({}), '待确认');
  });

  testWidgets('HTTP 检索关联节点，按 2xx 筛选保留分流，但不展示已排除连接', (t) async {
    final a = await _start(t);
    a.history = [
      {
        ...a.route(),
        'chain': ['OsakaNode', '策略'],
        'flow': 'f',
      },
    ];
    a.requestsHTTP = [a.http('allowed.test')];
    a.filters = {
      'statuses': ['2xx'],
      'methods': ['GET'],
      'paths': ['/view'],
    };
    await _tap(t, 'HTTP');
    await t.enterText(find.byType(TextField).first, 'OsakaNode');
    await t.pumpAndSettle();
    await _tap(t, 'https://allowed.test/view');
    expect(find.textContaining('OsakaNode').evaluate(), isNotEmpty);
    expect(find.textContaining('策略 → OsakaNode'), findsOneWidget);
    a.history = [
      {...a.history.first, 'target': 'secret.test:443'},
    ];
    a.filters = {
      'statuses': ['2xx'],
      'excludeHosts': ['secret.test'],
    };
    a.emit('reset');
    await _drain(t);
    expect(find.text('没有匹配的流量'), findsOneWidget);
    await t.enterText(find.byType(TextField).first, '');
    await t.pumpAndSettle();
    await _tap(t, 'https://allowed.test/view');
    expect(find.textContaining('OsakaNode'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('已标记独立于最近 500 条，重新打开后分页查找并继续应用排除策略', (t) async {
    final a = await _start(t);
    a.requestsHTTP = [a.http('allowed.test')];
    await _tap(t, 'HTTP');
    await _tap(t, 'https://allowed.test/view');
    await t.tap(find.byTooltip('标记'));
    await t.pumpAndSettle();
    await _tap(t, '已标记');
    a.secondPage = a.requestsHTTP;
    a.requestsHTTP = [
      for (int i = 0; i < 500; i++)
        {...a.http('other.test'), 'id': 'other$i', 'seq': 12 + i},
    ];
    for (final row in a.requestsHTTP) {
      a.emit('http', row);
    }
    await _drain(t);
    expect(find.text('https://allowed.test/view'), findsOneWidget);
    await _tap(t, '连接');
    await _tap(t, '已标记');
    expect(find.text('https://allowed.test/view'), findsOneWidget);
    expect(find.textContaining('other.test'), findsNothing);
    a.filters = {
      'excludeHosts': ['allowed.test'],
    };
    a.emit('reset');
    await _drain(t);
    expect(find.text('没有匹配的流量'), findsOneWidget);
    a.filters = {};
    a.secondPage = [];
    a.emit('reset');
    await _drain(t);
    expect(find.text('标记的会话已过期'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('暂停流式详情不读正文，恢复时只请求所选会话的增量', (t) async {
    final a = await _start(t);
    a.delta = {'offset': 501, 'retained': 2, 'row': a.stream(502)};
    a.streams = [a.stream(501)];
    await _tap(t, '流式');
    await _tap(t, 'https://allowed.test/stream');
    await t.tap(find.byTooltip('暂停滚动'));
    await t.pumpAndSettle();
    a.requests.clear();
    a.streams = [a.stream(502)];
    for (int i = 0; i < 10; i++) {
      a.emit('stream', {...a.stream(502), 'messages': <Json>[]});
      await _drain(t);
    }
    a.emit('reset');
    await _drain(t);
    expect(find.text('message 501'), findsOneWidget);
    expect(
      a.requests.where((s) => s.endsWith('/s') || s == '/procs/timeline'),
      isEmpty,
    );
    await t.tap(find.byTooltip('继续跟随'));
    await t.pumpAndSettle();
    expect(a.cursor, '501');
    expect(find.text('message 502'), findsOneWidget);
    expect(find.textContaining('累计 502 条 · 保留最近 2 条'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  test('增量拼接遵循服务端保留窗口和累计序号，不能跨会话拼接', () {
    final prior = <String, dynamic>{
      'id': 's',
      'messageCount': 100,
      'messages': <Json>[
        {'data': 'old'},
        {'data': 'keep'},
      ],
    };
    final patch = <String, dynamic>{
      'offset': 100,
      'retained': 2,
      'row': <String, dynamic>{
        'id': 's',
        'messageCount': 101,
        'messages': <Json>[
          {'data': 'new'},
        ],
      },
    };
    final result = mergeCaptureTimeline(prior, patch);
    expect((result['messages'] as List).map((x) => x['data']), ['keep', 'new']);
    expect(
      () => mergeCaptureTimeline({...prior, 'id': 'other'}, patch),
      throwsFormatException,
    );
    expect(
      () => mergeCaptureTimeline({...prior, 'messageCount': 95}, patch),
      throwsFormatException,
    );
    final reset = mergeCaptureTimeline(prior, {...patch, 'retained': 1});
    expect(reset['messages'], hasLength(1));
  });

  testWidgets('实时会话随协议切换，过滤条件失配立即关闭详情', (t) async {
    final api = await _start(t);
    api.filters = {
      'hosts': ['allowed.test'],
    };
    await _tap(t, 'HTTP');
    api.requestsHTTP = [api.http('allowed.test')];
    api.emit('http', api.requestsHTTP.single);
    await _drain(t);
    await _tap(t, 'https://allowed.test/view');
    expect(
      find.textContaining('visible only for allowed.test'),
      findsOneWidget,
    );
    api.requestsHTTP = [api.http('hidden.test')];
    api.emit('http', api.requestsHTTP.single);
    await _drain(t);
    expect(find.textContaining('visible only for'), findsNothing);
    expect(find.textContaining('hidden.test'), findsNothing);
    await _tap(t, 'WebSocket');
    api.emit('http', api.http('allowed.test'));
    api.emit('ws', {
      'id': 'ws',
      'url': 'wss://allowed.test/socket',
      'status': 'open',
      'seq': 15,
    });
    await _drain(t);
    expect(find.text('https://allowed.test/view'), findsNothing);
    expect(find.text('wss://allowed.test/socket'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('推送合并定时器等待时断线，重连仍能即时更新', (t) async {
    final api = await _start(t);
    await _tap(t, 'HTTP');
    api.emit('http', api.http('before.test'));
    api.sockets.last.addError(StateError('disconnect'));
    await t.pump(const Duration(milliseconds: 1600));
    await t.pumpAndSettle();
    expect(api.sockets.length, greaterThan(1));
    api.emit('ready');
    await _drain(t);
    api.emit('http', api.http('after.test'));
    await _drain(t);
    expect(find.text('https://after.test/view'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('请求详情加载中收到下一批流消息时，最终消息仍可见', (t) async {
    final api = await _start(t);
    api.streams = [api.stream(1)];
    await _tap(t, '流式');
    await _tap(t, 'https://allowed.test/stream');
    expect(find.text('message 1'), findsOneWidget);
    final previous = Completer<Json>();
    api.delay = previous;
    api.streams = [api.stream(2)];
    api.emit('stream', api.streams.single);
    await _drain(t);
    api.streams = [api.stream(3)];
    api.emit('stream', api.streams.single);
    await _drain(t);
    previous.complete(api.stream(2));
    await _drain(t);
    expect(find.text('message 3'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('连接快照更新后已选详情能显示最新 TLS 诊断', (t) async {
    final api = await _start(t);
    api.history = [api.route()];
    api.emit('route', api.history.single);
    await _drain(t);
    await _tap(t, 'allowed.test:443');
    api.emit('tls', {'id': 11, 'tls': 'live-tls'});
    await _drain(t);
    expect(find.text('TLS · live-tls'), findsOneWidget);
    api.history = [api.route(tls: true)];
    api.emit('reset');
    await _drain(t);
    expect(find.text('TLS · fixture-tls'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('初次打开流详情的慢响应不能覆盖其间推送的最新记录', (t) async {
    final api = await _start(t);
    api.streams = [api.stream(1)];
    await _tap(t, '流式');
    final previous = Completer<Json>();
    api.delay = previous;
    await _tap(t, 'https://allowed.test/stream');
    api.streams = [api.stream(2)];
    api.emit('stream', api.streams.single);
    await _drain(t);
    previous.complete(api.stream(1));
    await _drain(t);
    expect(find.text('message 2'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('独立工作台关闭后退订，主页面继续使用同一内核查看诊断报告', (t) async {
    final api = await _start(t, only: false);
    await _tap(t, '抓包工作台');
    expect(api.sockets.single.hasListener, true);
    api.emit('ready');
    await _drain(t);
    await t.tap(find.byTooltip('返回主窗口'));
    await t.pumpAndSettle();
    expect(api.sockets.single.hasListener, false);
    expect(api.closed, false);
    await _tap(t, '设置');
    final entry = find.text('日志与诊断报告');
    await t.scrollUntilVisible(
      entry,
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await _tap(t, '日志与诊断报告');
    expect(find.text('诊断与操作日志'), findsOneWidget);
    expect(api.requests.where((p) => p == '/procs/report'), hasLength(1));
    await t.pumpWidget(const SizedBox());
  });
}
