part of 'main.dart';

String _amount(num value) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  var i = 0;
  while (value >= 1024 && i < units.length - 1) {
    value = value / 1024;
    i++;
  }
  return '${value.toStringAsFixed(i == 0 ? 0 : 1)} ${units[i]}';
}

class TrafficStatsPage extends _InsightsPage {
  const TrafficStatsPage({super.key, required super.gateway, super.frame});

  @override
  State<TrafficStatsPage> createState() => _TrafficStatsState();
}

class NodeHealthPage extends _InsightsPage {
  const NodeHealthPage({super.key, required super.gateway, super.frame});

  @override
  State<NodeHealthPage> createState() => _NodeHealthState();
}

abstract class _InsightsPage extends StatefulWidget {
  const _InsightsPage({super.key, required this.gateway, this.frame});
  final Gateway gateway;
  final SectionFrame? frame;
}

abstract class _InsightsState<T extends _InsightsPage> extends State<T> {
  static const path = '/flowlens/insights';
  String get title;
  Widget report(bool narrow);
  bool loading = false;
  Json? data;
  String? selected;
  String error = '';
  Timer? timer;
  bool get enabled => data?['enabled'] == true;
  List<Json> get daily => _maps(data?['history']);
  DateTime get today => DateTime.parse(data!['today']);
  String get date => data!['day'];
  @override
  void initState() {
    super.initState();
    fetch();
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> fetch({String? action, String? day}) async {
    if (!mounted || widget.gateway.remote || loading) return;
    timer?.cancel();
    setState(() => loading = true);
    final key = day ?? selected;
    try {
      final Json result = action == null
          ? await widget.gateway.read(key == null ? path : '$path?day=$key')
          : await widget.gateway.post(path, {
              'action': action,
              'confirm': true,
            });
      if (!mounted) return;
      data = result;
      selected = action == null && key != result['today'] ? key : null;
      error = '';
    } catch (e) {
      error = e.toString().replaceFirst('Exception: ', '');
      if (mounted && action != null) {
        try {
          data = await widget.gateway.read(
            key == null ? path : '$path?day=$key',
          );
        } catch (_) {
          error += '；无法刷新本机状态，请稍后重试。';
        }
      }
    }
    if (!mounted) return;
    setState(() => loading = false);
    if (enabled && selected == null) {
      timer = Timer(const Duration(seconds: 15), () {
        if (mounted && ModalRoute.isCurrentOf(context) == true) {
          fetch();
        }
      });
    }
  }

  Future<void> configure(String action) async {
    timer?.cancel();
    final clear = action == 'clear', enable = action == 'enable';
    final title = clear
        ? '清空本地统计？'
        : enable
        ? '开启本地统计？'
        : '暂停统计？';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(
          clear
              ? '将同时清空本机的流量统计和节点健康记录，清空后无法恢复。抓包历史不受影响。'
              : enable
              ? '从新连接开始按应用、域名和出口累计字节，同时汇总你发起或授权的测速。仅在本机加密保留近 30 天，不保存请求内容。不会额外发起测速。'
              : '停止累计流量和测速，已保存的汇总仍可查看。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(
              clear
                  ? '确认清空'
                  : enable
                  ? '开启'
                  : '暂停',
            ),
          ),
        ],
      ),
    );
    if (mounted) await fetch(action: ok == true ? action : null);
  }

  String stamp(int delta) => DateTime(
    today.year,
    today.month,
    today.day - delta,
  ).toString().substring(0, 10);
  Widget tile(String title, String value, Color color) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: context.fl.compact),
        const SizedBox(height: 6),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: TextStyle(
              color: color,
              fontSize: 21,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
  @override
  Widget build(BuildContext context) {
    final actions = <Widget>[
      IconButton(
        tooltip: '刷新统计',
        onPressed: loading ? null : () => fetch(),
        icon: const Icon(Icons.refresh),
      ),
      IconButton(
        tooltip: '清空统计',
        onPressed: loading || data == null ? null : () => configure('clear'),
        icon: const Icon(Icons.delete_outline),
      ),
    ];
    final body = SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 880),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final narrow = constraints.maxWidth < 620;
              return ListView(
                key: PageStorageKey<String>(title),
                padding: EdgeInsets.all(narrow ? 14 : 24),
                children: [
                  if (error.isNotEmpty)
                    Text(error, style: TextStyle(color: context.fl.danger)),
                  if (loading) const LinearProgressIndicator(minHeight: 2),
                  if (data != null) ...[
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(enabled ? '正在统计' : '统计已暂停'),
                      subtitle: Text(
                        '流量统计和节点健康共用此开关。仅在本机加密保留近 30 天，不采集报文。',
                        style: context.fl.compact,
                      ),
                      value: enabled,
                      onChanged: loading
                          ? null
                          : (v) => configure(v ? 'enable' : 'disable'),
                    ),
                    if ((data?['warning'] ?? '') != '')
                      Text(
                        data!['warning'],
                        style: TextStyle(color: context.fl.danger),
                      ),
                    if (!enabled && daily.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 22),
                        child: Text(
                          '开启后从新连接和测速开始统计，已有抓包记录不会导入。',
                          style: context.fl.compact,
                        ),
                      )
                    else
                      report(narrow),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
    return widget.frame?.call(body, actions) ??
        Scaffold(
          appBar: AppBar(title: Text(title), actions: actions),
          body: body,
        );
  }
}

class _TrafficStatsState extends _InsightsState<TrafficStatsPage> {
  @override
  String get title => '流量统计';

  int limit = 40;
  String dimension = 'apps', query = '';

  int bytes(Json? row) =>
      (row?['up'] as int? ?? 0) + (row?['down'] as int? ?? 0);

  @override
  Widget report(bool narrow) {
    final current = data!['selected'] as Json?;
    final total = current?['total'] as Json?;
    final byDay = {for (final row in daily) row['day']: row};
    final raw = current?[dimension] as Json? ?? {};
    final entries =
        raw.entries.where((r) => r.key.toLowerCase().contains(query)).toList()
          ..sort((a, b) => bytes(b.value).compareTo(bytes(a.value)));
    final peak = entries.isEmpty ? 0 : bytes(entries.first.value);
    final dayIndex = List.generate(30, (i) => stamp(i)).indexOf(date);
    final barValues = [
      for (var i = 29; i >= 0; i--) bytes(byDay[stamp(i)]?['total']).toDouble(),
    ];
    final maxValue = barValues.fold<double>(1, (a, b) => b > a ? b : a);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              IconButton(
                tooltip: '前一天',
                onPressed: loading || dayIndex < 0 || dayIndex >= 29
                    ? null
                    : () => fetch(day: stamp(dayIndex + 1)),
                icon: const Icon(Icons.chevron_left),
              ),
              Expanded(
                child: Center(
                  child: Text(
                    date == data!['today'] ? '今天 · $date' : date,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              IconButton(
                tooltip: '后一天',
                onPressed: loading || dayIndex <= 0
                    ? null
                    : () => fetch(day: stamp(dayIndex - 1)),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        ),
        box([
          Row(
            children: [
              tile('总流量', _amount(bytes(total)), context.fl.text),
              gap,
              tile('↑ 上传', _amount(total?['up'] ?? 0), context.fl.secondary),
              gap,
              tile('↓ 下载', _amount(total?['down'] ?? 0), context.fl.primary),
            ],
          ),
          space,
          SizedBox(
            height: 72,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (int i = 0; i < 30; i++)
                  Expanded(
                    child: Tooltip(
                      message: '${stamp(29 - i)} · ${_amount(barValues[i])}',
                      child: InkWell(
                        onTap: loading ? null : () => fetch(day: stamp(29 - i)),
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: Container(
                            margin: const EdgeInsets.symmetric(horizontal: 1.5),
                            height: 4 + 68 * barValues[i] / maxValue,
                            decoration: BoxDecoration(
                              color: 29 - i == dayIndex
                                  ? context.fl.primary
                                  : barValues[i] > 0
                                  ? context.fl.secondary
                                  : context.fl.border,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 6,
            children: [
              Text(stamp(29).substring(5), style: context.fl.compact),
              Text(narrow ? '点选日期' : '点选日期查看明细', style: context.fl.compact),
              Text('今天', style: context.fl.compact),
            ],
          ),
        ]),
        Wrap(
          spacing: 8,
          runSpacing: 5,
          children: [
            for (final pair in [
              ('apps', '应用'),
              ('hosts', '域名'),
              ('nodes', '节点'),
            ])
              ChoiceChip(
                label: Text(pair.$2),
                selected: dimension == pair.$1,
                onSelected: (_) => setState(() {
                  dimension = pair.$1;
                  limit = 40;
                }),
              ),
          ],
        ),
        space,
        TextField(
          onChanged: (s) => setState(() {
            query = s.toLowerCase().trim();
            limit = 40;
          }),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: '筛选当前分类 · ${raw.length} 项',
          ),
        ),
        space,
        Text('按接入内核的实际字节汇总。同名项合并，未取得域名时显示 IP。', style: context.fl.compact),
        space,
        if (entries.isEmpty)
          Padding(
            padding: const EdgeInsets.all(22),
            child: Text(
              query.isEmpty ? '当天还没有流量记录' : '未找到匹配项',
              style: context.fl.compact,
            ),
          ),
        ListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: entries.length.clamp(0, limit),
          itemBuilder: (_, i) {
            final x = entries[i];
            return Padding(
              padding: const EdgeInsets.only(bottom: 17),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(x.key, overflow: TextOverflow.ellipsis),
                      ),
                      gap,
                      Text(_amount(bytes(x.value))),
                    ],
                  ),
                  const SizedBox(height: 7),
                  LinearProgressIndicator(
                    value: peak == 0 ? 0 : bytes(x.value) / peak,
                    color: context.fl.primary,
                    backgroundColor: context.fl.border,
                    borderRadius: BorderRadius.circular(3),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    '↑ ${_amount(x.value['up'])}    ↓ ${_amount(x.value['down'])}',
                    style: context.fl.compact,
                  ),
                ],
              ),
            );
          },
        ),
        if (entries.length > limit)
          TextButton(
            onPressed: () => setState(() => limit += 40),
            child: Text('再显示 40 项 · 已显示 $limit / ${entries.length}'),
          ),
      ],
    );
  }
}

class _NodeHealthState extends _InsightsState<NodeHealthPage> {
  @override
  String get title => '节点健康';

  String? node;

  @override
  Widget report(bool narrow) {
    final names = {
      for (final d in daily) ...(d['probes'] as Json).keys,
    }.toList()..sort();
    final name = names.contains(node) ? node : names.firstOrNull;
    final probes = {
      for (final row in daily)
        if (row['probes'][name] != null)
          row['day'] as String: row['probes'][name] as Json,
    };
    int sum(String key) => probes.values.fold(0, (n, x) => n + (x[key] as int));
    final count = sum('tests'), success = sum('ok');
    String ratio(int ok, int n) =>
        n == 0 ? '—' : '${(100 * ok / n).toStringAsFixed(1)}%';
    String avg(int ms, int ok) => ok == 0 ? '—' : '${(ms / ok).round()} ms';
    List<double?> series(bool delay) => [
      for (int i = 29; i >= 0; i--) point(probes[stamp(i)], delay),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        space,
        box([
          Text(
            '取手动测速和智能选路探测结果，按节点名称和自然日汇总。空白日期没有样本，失败只计入可用率。',
            style: context.fl.compact,
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () async {
                await Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => SmartRoutingPage(gateway: widget.gateway),
                  ),
                );
                if (mounted) fetch();
              },
              icon: const Icon(Icons.auto_graph),
              label: const Text('智能选路与定时测速'),
            ),
          ),
        ]),
        if (names.isEmpty)
          Center(child: Text('还没有测速记录，可到代理节点页测速。', style: context.fl.compact))
        else ...[
          DropdownButton<String>(
            value: name,
            isExpanded: true,
            items: [
              for (final n in names)
                DropdownMenuItem(
                  value: n,
                  child: Text(n, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => setState(() => node = v),
          ),
          space,
          box([
            Row(
              children: [
                tile('30 天均值', avg(sum('millis'), success), context.fl.primary),
                gap,
                tile('可用率', ratio(success, count), context.fl.secondary),
                gap,
                tile('探测次数', '$count', context.fl.text),
              ],
            ),
            space,
            for (final delay in [true, false]) ...[
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 6,
                children: [
                  Text(
                    delay ? '平均延迟 · ms' : '可用率 · %',
                    style: context.fl.compact,
                  ),
                  Text(delay ? '低延迟更好' : '0 – 100%', style: context.fl.compact),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 84,
                child: CustomPaint(
                  painter: _TrendPainter(series(delay), delay, context.fl),
                ),
              ),
              Row(
                children: [
                  Text(stamp(29).substring(5), style: context.fl.compact),
                  const Spacer(),
                  Text('今天', style: context.fl.compact),
                ],
              ),
              space,
            ],
          ]),
          for (final d in probes.entries.toList().reversed)
            Builder(
              builder: (context) {
                final result = Text(
                  '${avg(d.value['millis'], d.value['ok'])} · ${ratio(d.value['ok'], d.value['tests'])}',
                );
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(d.key),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '成功 ${d.value['ok']} / ${d.value['tests']} 次',
                        style: context.fl.compact,
                      ),
                      if (narrow) result,
                    ],
                  ),
                  trailing: narrow ? null : result,
                );
              },
            ),
        ],
      ],
    );
  }

  double? point(Json? v, bool delay) {
    if (v == null) return null;
    if (delay) return v['ok'] == 0 ? null : v['millis'] / v['ok'];
    return v['tests'] == 0 ? null : 100 * v['ok'] / v['tests'];
  }
}

class _TrendPainter extends CustomPainter {
  _TrendPainter(this.values, this.delay, this.palette);
  final _Palette palette;
  final List<double?> values;
  final bool delay;
  @override
  void paint(Canvas canvas, Size size) {
    final axis = Paint()..color = palette.border;
    for (int i = 0; i <= 2; i++) {
      final y = 5 + (size.height - 10) * i / 2;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), axis);
    }
    final peak = delay
        ? values.whereType<double>().fold<double>(1, (a, b) => a > b ? a : b)
        : 100;
    final stroke = Paint()
      ..color = delay ? palette.primary : palette.secondary
      ..strokeWidth = 2
      ..isAntiAlias = true;
    Offset? prior;
    for (int i = 0; i < values.length; i++) {
      final v = values[i];
      if (v == null) {
        prior = null;
        continue;
      }
      final p = Offset(
        4 + (size.width - 8) * i / (values.length - 1),
        size.height - 5 - (size.height - 10) * v / peak,
      );
      if (prior != null) canvas.drawLine(prior, p, stroke);
      canvas.drawCircle(p, 3.2, stroke);
      prior = p;
    }
  }

  @override
  bool shouldRepaint(_TrendPainter old) =>
      old.palette != palette || old.delay != delay || old.values != values;
}
