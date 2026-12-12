part of 'main.dart';

String _showTime(dynamic value) =>
    value is num ? '${value.toStringAsFixed(2)} ms' : '未记录';

String _targetHost(Json item, Json route) {
  final fromUrl = Uri.tryParse(item['request']?['url'] ?? '')?.host ?? '';
  if (fromUrl.isNotEmpty) return fromUrl;
  return route['host'] ??
      Uri.tryParse('tcp://${route['target'] ?? ''}')?.host ??
      '';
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
    final linked = item['request'] == null ? item : routeByFlow[item['id']];
    final Json route = linked != null && policy?.matches(linked) == true
        ? linked
        : {};
    final host = _targetHost(item, route);
    final process = route['process'] ?? item['processName'] ?? '';
    final domain = host.isNotEmpty && InternetAddress.tryParse(host) == null;
    final source = api;
    final snapshot = generation;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final position = overlay.globalToLocal(anchor);
    final actions = <String, String>{
      'info': '路由与时序',
      if (!remote && route.isNotEmpty) ...{
        'trace': '按当前规则模拟',
        if (domain) ...{'domain': '此域名直连', 'group': '为此域名选择策略组'},
        if (process.isNotEmpty) 'app': '为此应用选择策略组',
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
    final linked = item['request'] == null ? item : routeByFlow[item['id']];
    final Json route = linked != null && policy?.matches(linked) == true
        ? linked
        : {};
    final String flow = item['request'] != null
        ? item['id']
        : route['flow'] ?? '';
    final host = _targetHost(item, route);
    final String process = route['process'] ?? item['processName'] ?? '';
    final source = api;
    final current = generation;
    Json times = {};
    if (selected == null && flow.isNotEmpty) {
      try {
        times = await source.read(
          '/procs/timing?flow=${Uri.encodeQueryComponent(flow)}',
        );
      } catch (_) {
        // Older paired devices may only return a route.
      }
    }
    if (!mounted ||
        current != generation ||
        source != api ||
        !_matchesRow(item)) {
      return;
    }
    final String action =
        selected ??
        await showDialog<String>(
          context: context,
          builder: (c) => _RouteDialog(
            item: item,
            route: route,
            times: times,
            host: host,
            process: process,
            editable: !remote,
          ),
        ) ??
        '';
    if (!mounted || current != generation || api != source || action.isEmpty) {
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
          await local!.read('/procs/filters'),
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
          await local!.read('/procs/filters'),
        );
        if (!mounted || api != source) return;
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
    if (remote || working) return;
    if (action == 'compare') {
      await openNetworkHealth(host: host);
      return;
    }
    if (route.isEmpty) return;
    try {
      final Json config = await source.read('/procs/config');
      if (!mounted || api != source) return;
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
      if (target == null || !mounted || api != source) return;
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
      final Json check = await source.post('/procs/config', {
        ...body,
        'checkOnly': true,
        'sample': {
          'id': route['id'],
          'flow': route['flow'] ?? '',
          if (byApp) 'application': true,
        },
      });
      if (!mounted || api != source) return;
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
          api != source) {
        return;
      }
      await perform(() async {
        await source.post('/procs/config', body);
        notify('规则已应用，可从配置历史恢复。');
      });
    } catch (e) {
      notify('$e'.replaceFirst('Exception: ', ''));
    }
  }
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
    final List chain = route['chain'] ?? const [];
    final int? code = item['response']?['status'];
    final error = item['error'] ?? route['error'] ?? '';
    final values = <String, String>{
      '应用': process.isEmpty ? '未识别' : process,
      '目标': route['target'] ?? host,
      if (route['ip'] != null) '目标地址': route['ip'],
      if (times['ips'] != null) 'DNS 结果': (times['ips'] as List).join('  '),
      '命中原因': routeReason(route),
      if (route['policy'] != null) '目标策略': route['policy'],
      if (chain.isNotEmpty) '策略路径': chain.reversed.join(' → '),
      if (chain.isNotEmpty) '最终出口': chain.first,
      if (item['request'] != null)
        'HTTP': '${item['request']['method'] ?? ''}  ${code ?? "未收到响应"}',
      if (times['tlsVersion'] != null) '上游 TLS': times['tlsVersion'],
      if (route['tls'] != null) '握手诊断': route['tls'],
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
    return AlertDialog(
      scrollable: true,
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
                    SizedBox(width: 85, child: Text(v.key, style: compact)),
                    Expanded(child: SelectableText(v.value, style: mono)),
                  ],
                ),
              ),
            const Divider(),
            if (item['request'] != null || times.isNotEmpty) ...[
              for (final stage in stages.entries)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(child: Text(stage.value)),
                      Text(_showTime(times[stage.key]), style: mono),
                    ],
                  ),
                ),
              if (item['duration'] != null)
                Text('请求总耗时　${_showTime(item['duration'])}'),
              const Text(
                '从发完请求到收到第一个字节计为等待首字节。复用连接、远端解析或未完成的阶段可能没有本机记录。',
                style: compact,
              ),
            ] else
              const Text('此连接没有可关联的 HTTP 时序。', style: compact),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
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
                if (editable && route.isNotEmpty && process.isNotEmpty)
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
