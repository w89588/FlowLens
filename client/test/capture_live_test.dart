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
        return [...requestsHTTP];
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
  await t.pumpWidget(ProcsApp(gateway: api, captureOnly: only));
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
