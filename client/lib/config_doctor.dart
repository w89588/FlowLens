part of 'main.dart';

class _SubscriptionUsage extends StatelessWidget {
  const _SubscriptionUsage({required this.data});
  final Json data;
  String size(num n) {
    var value = n.toDouble();
    var i = 0;
    const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB'];
    while (value >= 1024 && i < units.length - 1) {
      value /= 1024;
      i++;
    }
    return '${value.toStringAsFixed(i == 0 ? 0 : 2)} ${units[i]}';
  }

  @override
  Widget build(BuildContext context) {
    final up = data['upload'] as int?,
        down = data['download'] as int?,
        cap = data['total'] as int?;
    final used = up != null && down != null ? up.toDouble() + down : null;
    final ratio = used != null && cap != null && cap > 0 ? used / cap : null;
    final expiry = data['expire'];
    final expires = expiry is int && expiry > 0 && expiry <= 253402300799
        ? DateTime.fromMillisecondsSinceEpoch(expiry * 1000)
        : null;
    final left = expires?.difference(DateTime.now());
    final checked = data['checked'];
    final details = [
      if (used != null)
        '已用 ${size(used)}'
      else if (down != null)
        '下载 ${size(down)}'
      else if (up != null)
        '上传 ${size(up)}',
      if (cap != null && cap > 0) '总量 ${size(cap)}',
      if (ratio != null) ratio >= 1 ? '已用尽' : '剩余 ${size(cap! - used!)}',
      if (expires != null)
        '${expires.toString().split(' ').first} ${left!.isNegative ? '已到期' : '到期'}',
    ];
    if (details.isEmpty) return const SizedBox.shrink();
    final alert = (ratio ?? 0) >= 0.9 || left != null && left.inDays < 7;
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            details.join('  ·  '),
            style: context.fl.compact.copyWith(
              color: alert ? context.fl.warning : context.fl.primary,
            ),
          ),
          if (ratio != null) ...[
            const SizedBox(height: 7),
            LinearProgressIndicator(
              value: ratio.clamp(0.0, 1.0),
              color: alert ? context.fl.warning : context.fl.primary,
              backgroundColor: context.fl.border,
            ),
          ],
          if (checked is int && checked >= 0 && checked <= 253402300799000)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                '订阅方提供  ·  ${DateTime.fromMillisecondsSinceEpoch(checked).toString().substring(0, 16)} 更新',
                style: context.fl.compact,
              ),
            ),
        ],
      ),
    );
  }
}

extension _ConfigDoctor on _MihomoState {
  Future<void> inspectDraft() => task(() async {
    final Json result = await widget.gateway.post('/flowlens/config', {
      ...draft.request(check: true),
      'inspect': true,
    });
    if (!mounted) return;
    final issues = _maps(result['issues']);
    final count = result['count'] as int? ?? issues.length;
    mutate(() {
      busy = false;
      draft.checked = result['valid'] == true;
    });
    final picked = await showDialog<Json>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        title: const Text('配置体检'),
        content: SizedBox(
          width: 540,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                draft.checked ? '内核预检通过' : '内核预检失败',
                style: TextStyle(
                  color: draft.checked ? context.fl.primary : context.fl.danger,
                  fontSize: 17,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '${draft.dirty ? '包含未应用的修改' : '当前配置'}  ·  ${proxies.length} 个节点  ·  ${groups.length} 个策略组  ·  ${rules.length} 条规则',
                style: context.fl.compact,
              ),
              space,
              if (issues.isEmpty) const Text('未发现常见配置问题。连通性可在网络诊断中单独测试。'),
              for (final row in issues)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    row['level'] == 'info'
                        ? Icons.info_outline
                        : Icons.warning_amber_rounded,
                    color: switch (row['level']) {
                      'error' => context.fl.danger,
                      'warning' => context.fl.warning,
                      _ => context.fl.primary,
                    },
                  ),
                  title: Text(
                    row['message'],
                    style: const TextStyle(fontSize: 14),
                  ),
                  subtitle: Text(
                    [
                      _miSections[row['section']],
                      if (row['row'] >= 0) '第 ${row['row'] + 1} 项',
                    ].join('  ·  '),
                    style: context.fl.compact,
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.pop(c, row),
                ),
              if (count > issues.length)
                Text(
                  '共 $count 项，先显示 ${issues.length} 项。修改后可再次检查。',
                  style: context.fl.compact,
                ),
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
    if (!mounted || picked == null) return;
    badTab = picked['section'];
    badRow = picked['row'];
    if (badRow == -1) locate(picked['message']);
    goToIssue();
  });
  Future<void> simulateDraft() async {
    if (widget.gateway.remote || busy) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _SimulationDialog(
        gateway: widget.gateway,
        body: draft.request(check: true),
      ),
    );
  }
}

class _SimulationDialog extends StatefulWidget {
  const _SimulationDialog({
    required this.gateway,
    required this.body,
    this.sample,
  });
  final Gateway gateway;
  final Json body;
  final Json? sample;
  @override
  State<_SimulationDialog> createState() => _SimulationDialogState();
}

class _SimulationDialogState extends State<_SimulationDialog> {
  String host = '',
      ip = '',
      process = '',
      port = '443',
      network = 'tcp',
      error = '';
  Json? result;
  bool busy = false;
  @override
  void initState() {
    super.initState();
    if (widget.sample != null) unawaited(run());
  }

  Future<void> run() async {
    if (busy) return;
    final n = int.tryParse(port.trim());
    setState(() {
      busy = true;
      result = null;
      error = '';
    });
    try {
      if (widget.sample == null && (n == null || n < 1 || n > 65535)) {
        throw const FormatException('请输入 1 至 65535 的端口号');
      }
      final Json response = await widget.gateway.post('/flowlens/config', {
        ...widget.body,
        'checkOnly': true,
        'sample': {
          'trace': true,
          ...?widget.sample,
          if (widget.sample == null) ...{
            'host': host.trim(),
            'ip': ip.trim(),
            'port': n,
            'network': network,
            'process': process.trim(),
          },
        },
      });
      if (mounted) result = response['simulation'];
    } catch (e) {
      if (mounted) error = '$e'.replaceFirst('Exception: ', '');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void clear() {
    if (result != null || error.isNotEmpty) {
      setState(() {
        result = null;
        error = '';
      });
    }
  }

  Widget input(String label, ValueChanged<String> accept, {String? initial}) =>
      Padding(
        padding: const EdgeInsets.only(top: 10),
        child: TextFormField(
          enabled: !busy,
          initialValue: initial,
          onChanged: (s) {
            accept(s);
            clear();
          },
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(labelText: label, isDense: true),
          onFieldSubmitted: (_) => run(),
        ),
      );
  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('分流模拟'),
    content: SizedBox(
      width: 530,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '按配置顺序离线匹配，不发起请求或 DNS 查询。若有 IP 或进程规则，可补充相应信息。',
            style: context.fl.compact,
          ),
          if (widget.sample == null) ...[
            input('目标域名或 IP', (s) => host = s),
            Row(
              children: [
                Expanded(child: input('端口', (s) => port = s, initial: port)),
                gap,
                for (final p in ['tcp', 'udp'])
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: ChoiceChip(
                      label: Text(p.toUpperCase()),
                      selected: network == p,
                      onSelected: busy
                          ? null
                          : (_) => setState(() {
                              network = p;
                              result = null;
                            }),
                    ),
                  ),
              ],
            ),
            input('目标 IP（可选）', (s) => ip = s),
            input('进程名或包名（可选）', (s) => process = s),
          ],
          space,
          if (busy) const LinearProgressIndicator(),
          if (error.isNotEmpty)
            Text(error, style: TextStyle(color: context.fl.danger)),
          if (result != null) _TraceResult(data: result!),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
      if (widget.sample == null)
        FilledButton(onPressed: busy ? null : run, child: const Text('开始模拟')),
    ],
  );
}

String _traceChain(Json data) {
  final path = _strings(data['chain']);
  return path.isEmpty
      ? _nodeDisplayName('${data['result'] ?? '未知'}')
      : path.map(_nodeDisplayName).join(' → ');
}

class _TraceResult extends StatelessWidget {
  const _TraceResult({required this.data});
  final Json data;
  @override
  Widget build(BuildContext context) {
    final before = data['before'] as Json?;
    final steps = _maps(data['steps']);
    final prefix = data['applicationCount'] as int? ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (before != null) ...[
          Text('生效中  ·  ${_traceChain(before)}', style: context.fl.compact),
          if (before['complete'] == false)
            Text(before['note'], style: context.fl.compact),
          space,
        ],
        Text(
          '${before == null ? '预计出口' : '草稿出口'}  ·  ${_traceChain(data)}',
          style: TextStyle(
            color: context.fl.primary,
            fontWeight: FontWeight.w600,
          ),
        ),
        if ((data['note'] ?? '') != '')
          Text(data['note'], style: context.fl.compact),
        if (steps.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              '已检查 ${data['evaluated']} 条规则',
              style: const TextStyle(fontSize: 14),
            ),
            children: [
              for (final s in steps) ...[
                if (s['row'] > 41)
                  Text('省略中间 ${s['row'] - 41} 条', style: context.fl.compact),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          "${s['row'] <= prefix ? '应用' : '规则'} ${s['row'] <= prefix ? s['row'] : s['row'] - prefix}  ·  ${s['kind']}",
                          style: mono,
                        ),
                      ),
                      Flexible(
                        child: Text(s['state'], style: context.fl.compact),
                      ),
                    ],
                  ),
                ),
              ],
              if (data['evaluated'] > steps.length && steps.last['row'] == 40)
                Text('仅展示前 40 条。', style: context.fl.compact),
            ],
          ),
      ],
    );
  }
}
