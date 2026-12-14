import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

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
      case '/flowlens/status':
        return <String, dynamic>{
          'port': 17891,
          'capture': {'mode': 'all'},
          'mode': 'rule',
          'changes': true,
          'timeline': delta != null,
        };
      case '/flowlens/config':
        return <String, dynamic>{
          'revision': 'rev',
          'mode': 'rule',
          'subscription': false,
          'dns': <String, dynamic>{},
          'rules': <String>[],
        };
      case '/flowlens/report':
        return <String, dynamic>{
          'version': '0.8.0',
          'os': 'windows',
          'architecture': 'amd64',
          'generatedAt': 1770000000000,
          'running': true,
          'events': <Json>[],
        };
      case '/flowlens/filters':
        return filters;
      case '/flowlens/history':
        return [...history];
      case '/flowlens/timing':
        return <String, dynamic>{
          'ips': ['192.0.2.99'],
        };
      case '/api/sessions':
        if (Uri.parse(path).queryParameters['page'] == '2') {
          return [...secondPage];
        }
        return [...requestsHTTP];
      case '/flowlens/timeline':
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
  testWidgets('远程 HTTP 只关联精确 flow，同一连接的每个 flow 均可收到 TLS 诊断', (t) async {
    t.view.physicalSize = const Size(1420, 880);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final local = _LiveGateway(), phone = _LiveGateway();
    addTearDown(local.close);
    addTearDown(phone.close);
    phone.requestsHTTP = [phone.http('trustedtun.flowlens.test')];
    phone.history = [
      {...phone.route(), 'flow': 'other', 'process': 'other.package'},
      {
        ...phone.route(),
        'flow': 'f',
        'target': '192.0.2.15:443',
        'ip': '192.0.2.15',
        'host': 'trustedtun.flowlens.test',
        'process': 'dev.flowlens.localprobe',
      },
    ];
    await t.pumpWidget(
      MaterialApp(
        home: Workbench(gateway: local, paired: phone, captureOnly: true),
      ),
    );
    await t.pumpAndSettle();
    phone.emit('ready');
    await _drain(t);
    expect(find.textContaining('other.package'), findsNothing);
    expect(find.textContaining('dev.flowlens.localprobe'), findsWidgets);
    await t.enterText(find.byType(TextField).first, '192.0.2.15:443');
    await t.pumpAndSettle();
    await _tap(t, 'https://trustedtun.flowlens.test/view');
    expect(find.textContaining('192.0.2.15'), findsWidgets);
    await t.tap(find.byTooltip('路由与时序'));
    await t.pumpAndSettle();
    Finder inDialog(String text) => find.descendant(
      of: find.byType(AlertDialog),
      matching: find.textContaining(text),
    );
    expect(inDialog('192.0.2.99'), findsOneWidget);
    phone.emit('tls', {'id': '11', 'tls': '错误的连接'});
    phone.emit('tls', {'id': 12, 'tls': '错误的连接'});
    phone.emit('tls', {'id': 11, 'tls': '客户端拒绝了代理证书'});
    await _drain(t);
    expect(find.textContaining('错误的连接'), findsNothing);
    expect(find.text('TLS · 客户端拒绝了代理证书'), findsOneWidget);
    expect(inDialog('客户端拒绝了代理证书'), findsOneWidget);
    expect(inDialog('请核对手机'), findsOneWidget);
    expect(inDialog('该应用也可能不信任用户证书'), findsOneWidget);
    phone.history.last['tls'] = '命中自动直通名单，透传';
    phone.emit('reset');
    await _drain(t);
    expect(inDialog('客户端拒绝了代理证书'), findsNothing);
    expect(inDialog('暂时直通'), findsOneWidget);
    expect(inDialog('手机端「HTTPS 调试 → 自动直通」'), findsOneWidget);
    expect(inDialog('「重试」并重新发起请求'), findsOneWidget);
    expect(find.textContaining('暂停解密以避免反复失败'), findsWidgets);
    await _tap(t, '关闭');
    await t.enterText(find.byType(TextField).first, '');
    await t.pumpAndSettle();
    await _tap(t, 'https://trustedtun.flowlens.test/view');
    await t.tap(find.byTooltip('路由与时序'));
    await t.pumpAndSettle();
    phone.history.last['tls'] = '客户端拒绝了代理证书';
    local.filters = {
      'excludeHosts': ['192.0.2.15'],
    };
    phone.emit('reset');
    await _drain(t);
    expect(inDialog('记录已过期或不再符合显示策略'), findsOneWidget);
    expect(inDialog('192.0.2.99'), findsNothing);
    expect(inDialog('暂时直通'), findsNothing);
    await _tap(t, '关闭');
    await _tap(t, 'https://trustedtun.flowlens.test/view');
    expect(find.textContaining('dev.flowlens.localprobe'), findsNothing);
    expect(find.text('排除域名或 IP · 192.0.2.15'), findsOneWidget);
    expect(find.textContaining('192.0.2.15'), findsOneWidget);
    expect(find.textContaining('客户端拒绝了代理证书'), findsNothing);
    phone.requestsHTTP.single['processName'] = 'fallback.package';
    local.filters = {
      'excludeApps': ['dev.flowlens.localprobe'],
    };
    phone.emit('reset');
    await _drain(t);
    expect(find.text('没有匹配的流量'), findsOneWidget);
    expect(find.textContaining('fallback.package'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('连接显示域名和 IP，窄屏可按原始 UID 筛选且不把 UID 当包名', (t) async {
    final a = await _start(t);
    t.view.physicalSize = const Size(320, 720);
    a.history = [
      {
        ...a.route(),
        'target': '[2001:db8::15]:443',
        'host': 'probe.test',
        'ip': '2001:db8::15',
        'process': 'UID 0',
      },
      {
        ...a.route(),
        'id': 12,
        'target': '192.0.2.16:443',
        'process': 'UID 10369',
      },
    ];
    a.emit('reset');
    await _drain(t);
    expect(find.text('probe.test:443'), findsOneWidget);
    expect(find.textContaining('2001:db8::15'), findsOneWidget);
    expect(find.textContaining('未获取域名'), findsOneWidget);
    expect(find.text('UID 10369 · 包名未知'), findsOneWidget);
    await t.tap(find.byTooltip('筛选应用'));
    await t.pumpAndSettle();
    await t.tap(find.text('UID 0 · 包名未知').last);
    await t.pumpAndSettle();
    expect(find.text('probe.test:443'), findsOneWidget);
    expect(find.text('192.0.2.16:443'), findsNothing);
    await t.tap(find.byTooltip('路由操作'));
    await t.pumpAndSettle();
    expect(find.text('为此应用选择策略组'), findsNothing);
    expect(find.text('加入应用显示策略'), findsOneWidget);
    await t.tapAt(const Offset(4, 4));
    await t.pumpAndSettle();
    await _tap(t, 'probe.test:443');
    expect(find.textContaining('2001:db8::15'), findsWidgets);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('手机连接列表为包名和握手错误单独留行', (t) async {
    final a = await _start(t);
    t.view.physicalSize = const Size(320, 720);
    a.history = [
      {
        ...a.route(),
        'target': '192.0.2.15:443',
        'host': 'stricttun.flowlens.test',
        'process': 'dev.flowlens.localprobe',
        'tls': '客户端拒绝了代理证书',
        'chain': null,
      },
    ];
    a.emit('reset');
    await _drain(t);
    expect(find.text('握手失败'), findsOneWidget);
    final name = find.text('dev.flowlens.localprobe');
    final tls = find.text('客户端拒绝了代理证书');
    expect(
      t.getTopLeft(name).dy,
      greaterThanOrEqualTo(
        t.getBottomLeft(find.text('stricttun.flowlens.test:443')).dy,
      ),
    );
    expect(
      t.getTopLeft(tls).dy,
      greaterThanOrEqualTo(t.getBottomLeft(name).dy),
    );
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('窄屏从行菜单打开路由时同步自动直通，不跟随相同 flow 换到其他连接', (t) async {
    final api = await _start(t);
    t.view.physicalSize = const Size(360, 600);
    api.history = [
      {...api.route(), 'flow': 'f'},
    ];
    api.requestsHTTP = [api.http('allowed.test')];
    await _tap(t, 'HTTP');
    await t.tap(find.byTooltip('路由操作'));
    await t.pumpAndSettle();
    await _tap(t, '路由与时序');
    expect(find.text('192.0.2.99'), findsOneWidget);
    api.emit('tls', {'id': 11, 'tls': '命中自动直通名单，透传'});
    await _drain(t);
    expect(find.text('重试方式'), findsOneWidget);
    expect(find.textContaining('「重试」并重新发起请求'), findsOneWidget);
    api.emit('route', {...api.history.single, 'id': 12, 'tls': '其他连接'});
    await _drain(t);
    expect(find.text('记录已过期或不再符合显示策略'), findsOneWidget);
    expect(find.text('192.0.2.99'), findsNothing);
    expect(find.text('重试方式'), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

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
      a.requests.where((s) => s.endsWith('/s') || s == '/flowlens/timeline'),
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
    await t.tap(find.byTooltip('路由与时序'));
    await t.pumpAndSettle();
    api.emit('tls', {'id': 11, 'tls': 'live-tls'});
    await _drain(t);
    expect(find.text('TLS · live-tls'), findsOneWidget);
    expect(find.text('live-tls'), findsOneWidget);
    api.history = [api.route(tls: true)];
    api.emit('reset');
    await _drain(t);
    expect(find.text('TLS · fixture-tls'), findsOneWidget);
    expect(find.text('live-tls'), findsNothing);
    expect(find.text('fixture-tls'), findsOneWidget);
    api.emit('route', {...api.route(), 'flow': 'other', 'tls': 'other-tls'});
    await _drain(t);
    expect(find.text('记录已过期或不再符合显示策略'), findsOneWidget);
    expect(find.text('fixture-tls'), findsNothing);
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
    expect(api.requests.where((p) => p == '/flowlens/report'), hasLength(1));
    await t.pumpWidget(const SizedBox());
  });
}
