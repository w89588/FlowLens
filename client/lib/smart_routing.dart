part of 'main.dart';

class SmartRoutingPage extends StatefulWidget {
  const SmartRoutingPage({super.key, required this.gateway});
  final Gateway gateway;
  @override
  State<SmartRoutingPage> createState() => _SmartRoutingState();
}

class _SmartRoutingState extends State<SmartRoutingPage> {
  static const path = '/flowlens/smart-routing';
  Json? data;
  Json get table => data?['table'] as Json? ?? const {};
  bool get enabled => data?['enabled'] == true;
  bool get probing => data?['busy'] == true;
  List<Json> get nodes => _maps(table['nodes']);
  Set<String> scope = {};
  String error = '', search = '';
  String? group;
  Timer? timer;
  bool loading = false, writing = false;
  @override
  void initState() {
    super.initState();
    fetch();
  }

  @override
  void dispose() {
    timer?.cancel();
    searchController.dispose();
    super.dispose();
  }

  Future<void> fetch() async {
    if (!mounted || widget.gateway.remote || loading || writing) return;
    timer?.cancel();
    loading = true;
    try {
      final query = Uri(
        path: path,
        queryParameters: group == null
            ? null
            : {'group': group!, if (scope.isNotEmpty) 'nodes': scope.join(',')},
      );
      final Json result = await widget.gateway.read(query.toString());
      if (!mounted) return;
      setState(() {
        data = result;
        group = table['group'];
        scope = _strings(result['scope']).toSet();
        error = '';
      });
    } catch (_) {
      if (mounted) setState(() => error = '读取智能选路状态失败，请检查本机内核。');
    } finally {
      loading = false;
      if (mounted) timer = Timer(Duration(seconds: probing ? 2 : 5), fetch);
    }
  }

  int interval = 180;
  bool automatic = false, scheduled = false;
  String feedback = '';
  final searchController = TextEditingController();
  String label(String id) => _nodeDisplayName(
    nodes.where((n) => n['id'] == id).firstOrNull?['name'] ?? '未知',
  );
  bool get locked => writing || loading;
  String get groupName => _nodeDisplayName(
    _maps(data?['groups'])
            .where((g) => g['id'] == group)
            .firstOrNull?['name'] ??
        '未知',
  );
  Future<bool> consent(String title, String body, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(16),
          title: Text(title),
          content: SizedBox(
            width: 430,
            child: Text(body, style: const TextStyle(height: 1.5)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;
  Future<void> run(String action) async {
    if (locked || widget.gateway.remote) return;
    timer?.cancel();
    setState(() {
      writing = true;
      feedback = '';
    });
    final enable = action == 'enable', once = action == 'probe';
    final test = once || enable && scheduled;
    final choose = action == 'switch' || enable && automatic;
    final details = scope.map(label).join('、');
    try {
      if (test &&
          !await consent(
            once ? '确认单次探测？' : '授权定时探测？',
            '策略组「$groupName」本次范围为 ${scope.length} 个节点。\n$details\n\n'
            '${once ? '仅执行一轮' : '启动后立即执行一轮，随后每 ${interval ~/ 60} 分钟一次'}，通过这些节点访问固定测速地址 https://www.gstatic.com/generate_204 。每轮最多 8 个节点，同时最多 2 个。'
            '测速服务可见出口 IP，会产生少量流量。结果进入内核测速历史，可能影响使用相同节点的自动策略。'
            '${enable ? '\n\n离开页面后继续运行，暂停、手动改选、重载配置或停止网络后撤销授权。' : ''}',
            once ? '开始探测' : '同意定时探测',
          )) {
        return;
      }
      if (!mounted) return;
      if (choose &&
          !await consent(
            enable ? '授权自动切换？' : '采用当前推荐？',
            enable
                ? '允许「$groupName」仅在以下节点间自动切换。\n$details\n\n'
                      '同一候选连续两轮领先且双方均有新样本才切换，两轮至少相隔 15 秒。切换后冷却 3 分钟。'
                      '${test ? '同时按已确认的间隔探测。' : '仅读取现有测速结果，不会主动探测。'}'
                      '\n\n离开页面后继续生效。手动改选本组、重载配置、停止网络或退出内核都会撤销授权。只更改本次运行的出口，不覆盖保存的选择。'
                : '将「$groupName」从「${_nodeDisplayName(table['currentName'])}」切换为「${label(table['best'])}」。仅影响后续新连接，不改变已保存的手动选择。',
            enable ? '同意自动切换' : '确认切换',
          )) {
        return;
      }
      if (!mounted) return;
      await widget.gateway.post(path, {
        'action': action,
        if (action != 'pause') ...{
          'group': group,
          'revision': table['revision'],
          'nodes': scope.toList(),
          if (test) 'confirmProbe': true,
          if (choose) 'confirmSwitch': true,
          if (enable && test) 'interval': interval,
          if (action == 'switch') 'target': table['best'],
        },
      });
      if (!mounted) return;
      setState(() {
        automatic = false;
        scheduled = false;
        feedback = switch (action) {
          'probe' => '已提交单次探测，结果将自动更新。',
          'pause' => '已暂停，当前出口保持不变。',
          _ => '',
        };
      });
    } catch (_) {
      if (mounted) setState(() => feedback = '未能执行操作，请检查网络入口、节点范围与当前选择，刷新后重试。');
    } finally {
      if (mounted) {
        setState(() => writing = false);
        await fetch();
      }
    }
  }

  Widget block(List<Widget> children) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: context.fl.surface,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: context.fl.border),
    ),
    child: Material(
      color: context.fl.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    ),
  );

  Widget heading(String title) => Text(
    title,
    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
  );
  Widget settings() {
    final wait = data!['wait'] as int? ?? 0;
    final canSwitch = scope.contains(table['current']) && scope.length >= 2;
    final canProbe = scope.isNotEmpty && !probing && wait == 0;
    final best = table['best'];
    final choices = {
      for (final g in _maps(data!['groups']))
        g['id'] as String: _nodeDisplayName(g['name']),
    };
    final auto = enabled && data!['auto'] == true;
    final cycle = data!['interval'] as int? ?? 0;
    final pending = data!['pending'] ?? '';
    final cooldown = data!['cooldown'] as int? ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error.isNotEmpty)
          Text(error, style: TextStyle(color: context.fl.danger)),
        if (feedback.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              feedback,
              style: context.fl.compact.copyWith(color: context.fl.secondary),
            ),
          ),
        block([
          Row(
            children: [
              Icon(Icons.route_outlined, color: context.fl.primary),
              gap,
              Expanded(
                child: heading(
                  enabled
                      ? '已授权 · 本次运行'
                      : probing
                      ? '探测中'
                      : '选路建议',
                ),
              ),
              if (enabled || probing)
                FilledButton.tonal(
                  onPressed: locked ? null : () => run('pause'),
                  child: const Text('暂停并撤销'),
                ),
            ],
          ),
          space,
          if (enabled) ...[
            Text('$groupName · ${scope.length} 个候选节点'),
            Text(
              [
                if (auto) '自动切换',
                if (cycle > 0) '每 ${cycle ~/ 60} 分钟探测',
                if (probing) '正在探测',
              ].join(' · '),
              style: context.fl.compact,
            ),
            if (auto && cooldown > 0)
              Text('切换冷却中，剩余 $cooldown 秒。', style: context.fl.compact),
            if (auto && pending != '')
              Text(
                '${label(pending)} 已领先一轮，等待双方下一轮样本。',
                style: context.fl.compact,
              ),
            Text(
              '离开页面后仍会运行。手动改选本组、重新加载配置或停止网络会撤销授权。',
              style: context.fl.compact,
            ),
          ] else
            DropdownButtonFormField<String>(
              key: ValueKey(group),
              initialValue: group,
              isExpanded: true,
              decoration: const InputDecoration(labelText: '手动策略组'),
              items: [
                for (final entry in choices.entries)
                  DropdownMenuItem(
                    value: entry.key,
                    child: Text(
                      entry.value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: locked || probing
                  ? null
                  : (id) {
                      if (id == null || id == group) return;
                      setState(() {
                        group = id;
                        scope.clear();
                        searchController.clear();
                        search = '';
                        feedback = '';
                        automatic = false;
                        scheduled = false;
                      });
                      fetch();
                    },
            ),
          if ((data!['message'] ?? '') != '') ...[
            const SizedBox(height: 6),
            Text(
              data!['message'],
              style: context.fl.compact.copyWith(color: context.fl.secondary),
            ),
          ],
          space,
          Text('当前出口  ${_nodeDisplayName(table['currentName'])}'),
          const SizedBox(height: 6),
          Text(
            best != null && best != '' ? '推荐出口  ${label(best)}' : '等待有效样本',
            style: TextStyle(
              fontSize: 17,
              color: context.fl.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          Text(table['reason'] ?? '', style: context.fl.compact),
          if (!enabled && !probing) ...[
            space,
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                OutlinedButton.icon(
                  onPressed: canProbe && !locked ? () => run('probe') : null,
                  icon: const Icon(Icons.speed, size: 18),
                  label: Text(wait > 0 ? '$wait 秒后可探测' : '探测一次'),
                ),
                FilledButton(
                  onPressed: table['switch'] == true && canSwitch && !locked
                      ? () => run('switch')
                      : null,
                  child: const Text('采用推荐'),
                ),
              ],
            ),
          ],
        ]),
        if (!enabled && !probing)
          block([
            heading('自动任务'),
            Text('默认关闭。只有勾选并确认授权后才会执行。', style: context.fl.compact),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('定时探测'),
              subtitle: Text(
                '只访问固定测速地址，每轮最多 8 个节点。',
                style: context.fl.compact,
              ),
              value: scheduled,
              onChanged: locked ? null : (v) => setState(() => scheduled = v),
            ),
            if (scheduled)
              Wrap(
                spacing: 6,
                children: [
                  for (final seconds in [60, 180, 300])
                    ChoiceChip(
                      label: Text('${seconds ~/ 60} 分钟'),
                      selected: interval == seconds,
                      onSelected: (_) => setState(() => interval = seconds),
                    ),
                ],
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('自动切换出口'),
              subtitle: Text(
                '需两轮新样本确认，切换后冷却 3 分钟。可单独启用并仅读取已有测速。',
                style: context.fl.compact,
              ),
              value: automatic,
              onChanged: locked ? null : (v) => setState(() => automatic = v),
            ),
            if (!canSwitch)
              Text(
                '请选择当前代理节点及至少一个备选节点。内置策略和嵌套组保持原样。',
                style: context.fl.compact,
              ),
            if (data!['running'] != true)
              Text('启动网络入口后才能启用自动任务。', style: context.fl.compact),
            if (automatic || scheduled) ...[
              space,
              FilledButton.tonal(
                onPressed:
                    !locked &&
                        canSwitch &&
                        (!scheduled || canProbe) &&
                        data!['running'] == true
                    ? () => run('enable')
                    : null,
                child: const Text('检查范围并授权'),
              ),
            ],
          ]),
        heading('候选节点  ${scope.length} / 8'),
        const SizedBox(height: 5),
        Text(
          '仅列出手动组内的代理节点，默认选入当前节点及靠前的备选。只统计固定测速地址最近 10 分钟内最多 5 次结果。探测失败率不代表 UDP 丢包率。',
          style: context.fl.compact,
        ),
        const SizedBox(height: 6),
        Text(
          '得分越低越好，按成功延迟中位数加 300 × 失败比例计算。最近一次需可用，至少两次成功且成功过半。连续两次失败或得分明显改善才建议切换。',
          style: context.fl.compact,
        ),
        space,
        TextField(
          controller: searchController,
          decoration: const InputDecoration(
            hintText: '筛选名称或协议',
            prefixIcon: Icon(Icons.search),
          ),
          onChanged: (v) => setState(() => search = v.trim().toLowerCase()),
        ),
        space,
      ],
    );
  }

  Widget metric(Json n) {
    final String id = n['id'];
    final on = scope.contains(id);
    final current = id == table['current'];
    final samples = n['samples'] as int, failures = n['failures'] as int;
    final status = samples == 0
        ? '未测'
        : n['available'] == true
        ? '可用'
        : '不可用';
    final caption = [
      n['kind'],
      status,
      if (current) '当前',
      if (id == table['best']) '推荐',
    ].join(' · ');
    return CheckboxListTile(
      key: ValueKey('smart-node-$id'),
      contentPadding: EdgeInsets.zero,
      value: on,
      controlAffinity: ListTileControlAffinity.leading,
      onChanged:
          locked ||
              enabled ||
              probing ||
              current ||
              (!on && scope.length >= 8) ||
              on && scope.length <= 1
          ? null
          : (v) {
              setState(() {
                if (v == true) {
                  scope.add(id);
                } else {
                  scope.remove(id);
                }
              });
              fetch();
            },
      title: Text(
        _nodeDisplayName(n['name']),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        [
          caption,
          if (samples > 0)
            '中位数 ${n['median'] == 0 ? '—' : '${n['median']} ms'} · 得分 ${n['median'] == 0 ? '—' : n['score']}',
          if (samples > 0)
            '探测失败 $failures/$samples（${(100 * failures / samples).round()}%） · 连续 ${n['consecutive']} 次',
        ].join('\n'),
        style: context.fl.compact.copyWith(
          color: current ? context.fl.primary : context.fl.muted,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = nodes
        .where(
          (n) =>
              search.isEmpty ||
              '${n['name']} ${n['kind']}'.toLowerCase().contains(search),
        )
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('智能选路'),
        actions: [
          if (!widget.gateway.remote)
            IconButton(
              tooltip: '刷新状态',
              icon: const Icon(Icons.refresh),
              onPressed: locked ? null : fetch,
            ),
        ],
      ),
      body: widget.gateway.remote
          ? const Center(child: Text('智能选路仅限本机'))
          : data == null
          ? Center(
              child: error.isEmpty
                  ? const CircularProgressIndicator()
                  : Text(error),
            )
          : table.isEmpty
          ? const Center(child: Text('请先配置一个手动策略组。'))
          : SafeArea(
              top: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: ListView.builder(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.all(14),
                    itemCount: visible.isEmpty ? 2 : visible.length + 1,
                    itemBuilder: (context, i) => i == 0
                        ? settings()
                        : visible.isEmpty
                        ? Text('没有匹配的代理节点', style: context.fl.compact)
                        : metric(visible[i - 1]),
                  ),
                ),
              ),
            ),
    );
  }
}
