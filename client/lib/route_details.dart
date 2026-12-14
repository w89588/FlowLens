part of 'main.dart';

String _showTime(dynamic value) =>
    value is num ? '${value.toStringAsFixed(2)} ms' : '未记录';

String _targetHost(Json item, Json route) {
  final fromUrl = Uri.tryParse(item['request']?['url'] ?? '')?.host ?? '';
  if (fromUrl.isNotEmpty) return fromUrl;
  return CaptureEndpoint(route).host;
}

const _tlsBypass = '命中自动直通名单，透传';

String? _tlsLabel(Json? route) =>
    route?['tls'] == _tlsBypass ? '自动直通 · 暂停解密以避免反复失败' : route?['tls'];

String? _tlsAdvice(Json item, Json? route, {required bool remote}) {
  final mobile = remote || Gateway.mobileHost;
  if (route?['tls'] == _tlsBypass) {
    final where = remote ? '手机端' : '';
    return '本次连接暂时直通，无法查看 HTTPS 明文。'
        '请在$where「HTTPS 调试 → 自动直通」查看原因。若为证书拒绝，请先确认应用信任本机的 FlowLens 根证书。'
        '修复后点「重试」并重新发起请求。这会移除所有应用对该主机和端口的自动直通记录。';
  }
  final rejected =
      route?['tls'] == '客户端拒绝了代理证书' ||
      (item['request']?['method'] == 'CONNECT' &&
          item['error'].toString().contains(
            'remote error: tls: unknown certificate',
          ));
  if (!rejected) return null;
  return mobile
      ? '请核对手机上安装的根证书是否与手机端 FlowLens 当前证书一致。即使已安装，该应用也可能不信任用户证书或启用了证书固定。'
      : '请核对客户端信任的根证书是否与当前 FlowLens 证书一致。该应用可能有独立的证书信任策略。';
}

String routeReason(Json route) {
  if (route.isEmpty) return '未找到该请求对应的连接记录';
  final rule = route['rule'] ?? '';
  final type = rule.toString().split(' ').first.toUpperCase();
  final how = switch (type) {
    'MATCH' => '没有更早的规则命中，使用兜底策略',
    'DIRECT' => '直连模式跳过规则列表',
    'GLOBAL' => '全局模式使用全局策略组',
    'RULE' => '没有规则命中，使用默认出口',
    'PROCESS-NAME' ||
    'PROCESSNAME' ||
    'PROCESS-PATH' ||
    'PROCESSPATH' => '发起连接的应用符合进程条件',
    'DOMAIN' ||
    'DOMAINSUFFIX' ||
    'DOMAIN-SUFFIX' ||
    'DOMAIN-KEYWORD' ||
    'DOMAINKEYWORD' => '目标域名符合条件',
    'RULE-SET' || 'RULESET' => '连接符合指定规则集',
    'GEOIP' || 'IPCIDR' || 'IP-CIDR' => '连接符合地址分类或网段条件',
    _ => '内核按顺序匹配到了这条规则',
  };
  return '$how\n$rule';
}

extension _RouteDetails on _Desk {
  Future<void> showRouteMenu(Json item, Offset anchor) async {
    if (!mounted || working || !_matchesRow(item)) return;
    final route = _linkedRoute(item) ?? <String, dynamic>{};
    final host = _targetHost(item, route);
    final process = _owner(item, route);
    final domain = host.isNotEmpty && InternetAddress.tryParse(host) == null;
    final source = api;
    final snapshot = generation;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final position = overlay.globalToLocal(anchor);
    final actions = <String, String>{
      'info': '路由与时序',
      if (_routeExit(route) != null) 'reverse': '反查同一出口',
      if (!remote && route.isNotEmpty) ...{
        'locate': '定位当前规则',
        'trace': '按当前规则模拟',
        if (domain) ...{'domain': '此域名直连', 'group': '为此域名选择策略组'},
        if (process.isNotEmpty && !_androidUid.hasMatch(process))
          'app': '为此应用选择策略组',
      },
      if (!remote && domain) 'compare': '对比节点访问此域名',
      if (host.isNotEmpty) ...{'filter': '加入域名显示策略', 'exclude': '排除此域名或 IP'},
      if (process.isNotEmpty) ...{
        'appFilter': '加入应用显示策略',
        'appExclude': '排除此应用',
      },
    };
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        position & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        for (final a in actions.entries)
          PopupMenuItem(value: a.key, child: Text(a.value)),
      ],
    );
    if (action == null ||
        !mounted ||
        api != source ||
        generation != snapshot ||
        !_matchesRow(item)) {
      return;
    }
    await showRouteDetails(item, selected: action == 'info' ? null : action);
  }

  Future<void> showRouteDetails(Json item, {String? selected}) async {
    final key = keyFor(item);
    final initial = _linkedRoute(item);
    final signature = policy?.signature;
    final String flow = item['request'] != null
        ? item['id']
        : item['flow'] ?? '';
    final source = api;
    final current = generation;
    final originalView = view;
    // A connection can carry several flows. Resolve the exact visible row
    // again on each update, and never switch to a different connection.
    var connection = initial?['id'];
    ({Json item, Json route})? visible() {
      if (!mounted ||
          current != generation ||
          originalView != view ||
          api != source ||
          policy?.signature != signature) {
        return null;
      }
      final row = _visibleRow(key);
      if (row == null) return null;
      final linked = _linkedRoute(row);
      if (connection != null && linked?['id'] != connection) return null;
      connection ??= linked?['id'];
      return (item: row, route: linked ?? <String, dynamic>{});
    }

    bool stillVisible() => visible() != null;
    Json times = {};
    // Timing can include resolved IP addresses. An excluded connection must
    // not reappear through a secondary lookup on its visible HTTP request.
    final hiddenRoute = initial == null && routeByFlow.containsKey(flow);
    if (selected == null && flow.isNotEmpty && !hiddenRoute) {
      try {
        times = await source.read(
          '/flowlens/timing?flow=${Uri.encodeQueryComponent(flow)}',
        );
      } catch (_) {
        // Older paired devices may only return a route.
      }
    }
    if (!mounted || !stillVisible() || routeDialogOpen) return;
    String? action = selected;
    if (action == null) {
      routeDialogOpen = true;
      try {
        action = await showDialog<String>(
          context: context,
          builder: (c) => ValueListenableBuilder<int>(
            valueListenable: detailsVersion,
            builder: (context, _, _) {
              final latest = visible();
              if (latest == null) {
                return AlertDialog(
                  title: const Text('记录已过期或不再符合显示策略'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: const Text('关闭'),
                    ),
                  ],
                );
              }
              final (item: row, route: route) = latest;
              return _RouteDialog(
                item: row,
                route: route,
                times: route.isEmpty && routeByFlow.containsKey(flow)
                    ? {}
                    : times,
                host: _targetHost(row, route),
                process: _owner(row, route),
                editable: !remote,
              );
            },
          ),
        );
      } finally {
        routeDialogOpen = false;
      }
    }
    final latest = visible();
    if (!mounted || latest == null || action == null || action.isEmpty) return;
    final (item: row, route: route) = latest;
    final host = _targetHost(row, route);
    final process = _owner(row, route);
    if (action == 'reverse') {
      final node = _routeExit(route);
      if (node == null) return;
      filter.text = '节点=$node';
      _search(filter.text);
      return;
    }
    if (['filter', 'exclude', 'appFilter', 'appExclude'].contains(action)) {
      final byApp = action.startsWith('app');
      final exclude = action == 'exclude' || action == 'appExclude';
      final field = byApp ? 'apps' : 'hosts';
      final key = exclude ? CaptureFilter.exclude(field) : field;
      final value = byApp ? process : host;
      if (value.isEmpty) return;
      try {
        final active = CaptureFilter.fromJson(
          await local!.read('/flowlens/filters'),
        );
        final next = CaptureFilter.fromJson({
          ...active.toJson(),
          key: {...active.values(key), value}.toList(),
        });
        if (!mounted ||
            api != source ||
            !await confirm(
              exclude ? '加入排除列表' : '加入显示策略',
              '将 $value 加入${byApp ? '应用' : '域名'}${exclude ? '排除' : '显示'}列表，保留其他条件。排除项优先，不改变采集和存档范围。',
              exclude ? '排除' : '加入',
            )) {
          return;
        }
        final latest = CaptureFilter.fromJson(
          await local!.read('/flowlens/filters'),
        );
        if (!mounted || !stillVisible()) return;
        if (latest.signature != active.signature) {
          notify('显示策略已变更，请重新选择');
          return;
        }
        await _applyPolicy(next);
      } catch (e) {
        notify('$e');
      }
      return;
    }
    if (remote || working || action == 'app' && _androidUid.hasMatch(process)) {
      return;
    }
    if (action == 'compare') {
      // A narrow capture window can have the selected request in a sheet.
      // Let the sheet close when that selection is cleared.
      selectPage(networkHealthPage, host: host);
      detailsVersion.value++;
      return;
    }
    if (route.isEmpty) return;
    try {
      final Json config = await source.read('/flowlens/config');
      if (!mounted || !stillVisible()) return;
      if (action == 'locate') {
        final Json check = await source.post('/flowlens/config', {
          'revision': config['revision'],
          'changes': <String, dynamic>{},
          'checkOnly': true,
          'sample': {
            'id': route['id'],
            'flow': route['flow'] ?? '',
            'trace': true,
          },
        });
        if (!mounted || !stillVisible()) return;
        final Json result = check['simulation'];
        final int matched = result['matched'] ?? 0;
        final int prefix = result['applicationCount'] ?? 0;
        final index = matched - prefix - 1;
        final rules = _strings(config['rules']);
        final valid = index >= 0 && index < rules.length;
        await showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('定位当前规则'),
            scrollable: true,
            content: SizedBox(
              width: 530,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '根据当前生效配置离线模拟。历史记录中的配置或节点选择可能已改变。',
                    style: context.fl.compact,
                  ),
                  space,
                  Text('记录命中　${route['rule']}'),
                  Text('记录出口　${chain(route)}'),
                  space,
                  if (valid) ...[
                    Text(
                      'Mihomo 配置 › 分流规则 › 第 ${index + 1} 条',
                      style: TextStyle(color: context.fl.primary),
                    ),
                    for (int i = index - 1; i <= index + 1; i++)
                      if (i >= 0 && i < rules.length)
                        Container(
                          color: i == index
                              ? context.fl.primary.withValues(alpha: .12)
                              : null,
                          padding: const EdgeInsets.all(8),
                          child: SelectableText(
                            '${i + 1}　${rules[i]}',
                            style: mono.copyWith(
                              color: i == index
                                  ? context.fl.primary
                                  : context.fl.muted,
                            ),
                          ),
                        ),
                  ] else if (matched > 0 && matched <= prefix)
                    Text('优先命中应用分流，第 $matched 条。请按进程名在应用分流中查看。')
                  else
                    const Text('当前未能定位普通分流规则。'),
                  space,
                  _TraceResult(data: result),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('关闭'),
              ),
            ],
          ),
        );
        return;
      }
      if (action == 'trace') {
        await showDialog<void>(
          context: context,
          builder: (_) => _SimulationDialog(
            gateway: source,
            body: {
              'revision': config['revision'],
              'changes': <String, dynamic>{},
            },
            sample: {'id': route['id'], 'flow': route['flow'] ?? ''},
          ),
        );
        return;
      }
      final domain = action == 'domain' || action == 'group';
      final List<String> groups = [
        'DIRECT',
        for (final g in config['proxy-groups']) g['name'] as String,
      ];
      final target = action == 'domain'
          ? 'DIRECT'
          : await showDialog<String>(
              context: context,
              builder: (c) => SimpleDialog(
                title: Text('为 ${domain ? host : process} 选择策略'),
                children: [
                  for (final name in groups)
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(c, name),
                      child: Text(_nodeDisplayName(name)),
                    ),
                ],
              ),
            );
      if (target == null || !mounted || !stillVisible()) return;
      final value = domain ? host : process;
      if ([
        value,
        target,
      ].any((s) => s.trim().isEmpty || s.contains(RegExp(r'[,\r\n]')))) {
        throw const FormatException('名称中有逗号或换行，请到分流规则页手动编辑');
      }
      final rule = '${domain ? "DOMAIN" : "PROCESS-NAME"},$value,$target';
      final byApp = !domain && config[_appPolicies] is List;
      final apps = _maps(config[_appPolicies]);
      bool sameApp(Json x) =>
          x['process'].toString().toLowerCase() == process.toLowerCase();
      final changes = {
        if (byApp)
          _appPolicies: <Json>[
            {
              'process': process,
              'target': target,
              'capture': apps.any((x) => sameApp(x) && x['capture'] == true),
            },
            for (final x in apps)
              if (!sameApp(x)) x,
          ]
        else
          'rules': [
            rule,
            for (final r in config['rules'])
              if (r != rule) r,
          ],
      };
      final body = {'revision': config['revision'], 'changes': changes};
      final Json check = await source.post('/flowlens/config', {
        ...body,
        'checkOnly': true,
        'sample': {
          'id': route['id'],
          'flow': route['flow'] ?? '',
          if (byApp) 'application': true,
        },
      });
      if (!mounted || !stillVisible()) return;
      final Json sim = check['simulation'];
      final before = chain(route);
      final mergeNote = byApp
          ? '保留原抓包名单。'
          : config['subscription'] != true
          ? ''
          : config['follow'] == true
          ? '更新订阅时合并新规则。'
          : '此配置使用固定的本地规则列表。';
      final preview =
          '${byApp ? '设置应用分流' : '新增首条规则'}\n$rule\n\n记录中的出口　${before.isEmpty ? route['policy'] ?? '未知' : before}\n${sim['before'] == null ? '' : '当前配置　${_traceChain(sim['before'])}\n'}应用后预计　${_traceChain(sim)}\n${sim['note']}\n\n只影响后续新连接。$mergeNote';
      if (!await confirm('分流模拟', preview, '应用规则') ||
          !mounted ||
          !stillVisible()) {
        return;
      }
      await perform(() async {
        await source.post('/flowlens/config', body);
        notify('规则已应用，可从配置历史恢复。');
      });
    } catch (e) {
      notify('$e'.replaceFirst('Exception: ', ''));
    }
  }
}

String? _routeExit(Json row) {
  final node = (row['chain'] as List?)?.firstOrNull;
  if (node is! String ||
      node.trim().isEmpty ||
      _nodeDisplayName(node) != node ||
      routeDisposition(row) == '待确认' ||
      row['error'] != null) {
    return null;
  }
  return node;
}

class _RouteDialog extends StatelessWidget {
  final Json item, route, times;
  final String host, process;
  final bool editable;
  const _RouteDialog({
    required this.item,
    required this.route,
    required this.times,
    required this.host,
    required this.process,
    required this.editable,
  });
  @override
  Widget build(BuildContext context) {
    final chain = (route['chain'] as List? ?? const [])
        .whereType<String>()
        .map(_nodeDisplayName)
        .toList();
    final int? code = item['response']?['status'];
    final error = item['error'] ?? route['error'] ?? '';
    final endpoint = CaptureEndpoint(route);
    final advice = _tlsAdvice(item, route, remote: !editable);
    final values = <String, String>{
      '应用': process.isEmpty ? '未识别' : _processLabel(process),
      '目标': endpoint.primary.isEmpty ? host : endpoint.primary,
      if (endpoint.secondary.isNotEmpty) '目标地址': endpoint.secondary.join('  '),
      if (endpoint.ipOnly) '域名': '此连接未记录域名',
      if (route['at'] is int)
        '连接时间': DateTime.fromMillisecondsSinceEpoch(route['at'])
            .toLocal()
            .toString(),
      if (route['protocol'] != null)
        '传输协议': route['protocol'].toString().toUpperCase(),
      if (route.isNotEmpty) '分流结果': routeDisposition(route),
      if (times['ips'] != null) 'DNS 结果': (times['ips'] as List).join('  '),
      '命中原因': routeReason(route),
      if (route['policy'] != null) '目标策略': _nodeDisplayName(route['policy']),
      if (chain.isNotEmpty) '策略路径': chain.reversed.join(' → '),
      if (chain.isNotEmpty) '最终出口': chain.first,
      if (item['request'] != null)
        'HTTP': '${item['request']['method'] ?? ''}  ${code ?? "未收到响应"}',
      if (times['tlsVersion'] != null) '上游 TLS': times['tlsVersion'],
      if (route['tls'] != null) '握手诊断': route['tls'],
      (route['tls'] == _tlsBypass ? '重试方式' : '证书检查'): ?advice,
      if (error != '' || times['failed'] != null || (code ?? 0) >= 400)
        '异常阶段':
            '${times['failed'] ?? ((code ?? 0) >= 400 ? "HTTP 响应 $code" : "连接或转发")} $error',
    };
    final stages = {
      'dns': 'DNS 解析',
      'tcp': 'TCP 连接',
      'tls': 'TLS 握手',
      'ttfb': '等待首字节',
      'download': '响应接收',
    };
    final peak = stages.keys
        .map((k) => times[k])
        .whereType<num>()
        .fold<num>(0, (longest, n) => n > longest ? n : longest);
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: const Text('路由与时序'),
      content: SizedBox(
        width: 540,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final v in values.entries)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 85,
                      child: Text(v.key, style: context.fl.compact),
                    ),
                    Expanded(child: SelectableText(v.value, style: mono)),
                  ],
                ),
              ),
            const Divider(),
            if (item['request'] != null || times.isNotEmpty) ...[
              if (peak > 0)
                Text('阶段耗时对比 · 按耗时最长的阶段缩放', style: context.fl.compact),
              for (final stage in stages.entries)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(stage.value),
                            if (peak > 0 && times[stage.key] is num)
                              Padding(
                                padding: const EdgeInsets.only(
                                  right: 12,
                                  top: 4,
                                ),
                                child: LinearProgressIndicator(
                                  minHeight: 4,
                                  value: ((times[stage.key] as num) / peak)
                                      .clamp(0.0, 1.0)
                                      .toDouble(),
                                  backgroundColor: context.fl.border,
                                  color: times[stage.key] == peak
                                      ? context.fl.primary
                                      : context.fl.secondary,
                                ),
                              ),
                          ],
                        ),
                      ),
                      Text(_showTime(times[stage.key]), style: mono),
                    ],
                  ),
                ),
              if (item['duration'] != null)
                Text('请求总耗时　${_showTime(item['duration'])}'),
              Text(
                '从发完请求到收到第一个字节计为等待首字节。复用连接、远端解析或未完成的阶段可能没有本机记录。',
                style: context.fl.compact,
              ),
            ] else
              Text('此连接没有可关联的 HTTP 时序。', style: context.fl.compact),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (_routeExit(route) != null)
                  OutlinedButton(
                    onPressed: () => Navigator.pop(context, 'reverse'),
                    child: const Text('反查同一出口'),
                  ),
                if (editable && route.isNotEmpty)
                  OutlinedButton(
                    onPressed: () => Navigator.pop(context, 'locate'),
                    child: const Text('定位当前规则'),
                  ),
                if (editable &&
                    route.isNotEmpty &&
                    host.isNotEmpty &&
                    InternetAddress.tryParse(host) == null)
                  OutlinedButton(
                    onPressed: () => Navigator.pop(context, 'domain'),
                    child: const Text('模拟域名直连'),
                  ),
                if (editable &&
                    route.isNotEmpty &&
                    host.isNotEmpty &&
                    InternetAddress.tryParse(host) == null)
                  OutlinedButton(
                    onPressed: () => Navigator.pop(context, 'group'),
                    child: const Text('选择域名策略组'),
                  ),
                if (editable && route.isNotEmpty)
                  OutlinedButton(
                    onPressed: () => Navigator.pop(context, 'trace'),
                    child: const Text('按当前规则模拟'),
                  ),
                if (editable &&
                    host.isNotEmpty &&
                    InternetAddress.tryParse(host) == null)
                  OutlinedButton(
                    onPressed: () => Navigator.pop(context, 'compare'),
                    child: const Text('对比节点'),
                  ),
                if (editable &&
                    route.isNotEmpty &&
                    process.isNotEmpty &&
                    !_androidUid.hasMatch(process))
                  OutlinedButton(
                    onPressed: () => Navigator.pop(context, 'app'),
                    child: const Text('模拟应用分流'),
                  ),
                if (host.isNotEmpty)
                  OutlinedButton(
                    onPressed: () => Navigator.pop(context, 'filter'),
                    child: const Text('加入显示策略'),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
