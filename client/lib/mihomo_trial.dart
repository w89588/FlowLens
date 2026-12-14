part of 'main.dart';

extension _TrialControls on _MihomoState {
  Future<void> setupGuide() async {
    final hasNodes =
        proxies.isNotEmpty || providers.any((p) => p['kind'] == 'proxy');
    final choice = await showDialog<String>(
      context: context,
      builder: (c) {
        Widget step(
          String action,
          String title,
          String subtitle,
          bool done, {
          bool enabled = true,
        }) => ListTile(
          enabled: enabled,
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            done ? Icons.check_circle : Icons.radio_button_unchecked,
            color: done ? context.fl.primary : context.fl.muted,
            size: 21,
          ),
          title: Text(
            title,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          subtitle: Text(subtitle, style: context.fl.compact),
          trailing: const Icon(Icons.chevron_right, size: 16),
          onTap: () => Navigator.pop(c, action),
        );
        return AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(14),
          title: const Text('配置向导'),
          content: SizedBox(
            width: 510,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                step(
                  'source',
                  '1   选择配置来源',
                  hasNodes
                      ? '已有 ${proxies.length} 个节点，可从配置库切换或导入文件。'
                      : '从本机文件、订阅或手动添加节点开始。',
                  hasNodes,
                ),
                step(
                  'route',
                  '2   选择出口和分流模板',
                  '${groups.length} 个策略组 · ${rules.length} 条规则。快速配置会生成一份可编辑的草稿。',
                  groups.isNotEmpty && rules.isNotEmpty,
                  enabled: hasNodes,
                ),
                step('review', '3   预检配置', '检查策略组、规则引用及本地依赖。', draft.checked),
                step(
                  'compare',
                  '4   对比出口',
                  '输入常用域名或 IP，离线比较当前配置与草稿。',
                  false,
                  enabled: draft.dirty,
                ),
                step(
                  'trial',
                  '5   限时试运行',
                  '检查实际连接后保留。超时会自动回退。',
                  false,
                  enabled: draft.dirty,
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
        );
      },
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'source':
        if (hasNodes) {
          await openLibrary();
        } else {
          await quickSetup();
        }
      case 'route':
        await quickSetup();
      case 'review':
        await submit(preview: true);
      case 'compare':
        await compareExits();
      case 'trial':
        await tryDraft();
    }
  }

  Future<void> compareExits() async {
    if (busy || !draft.dirty) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _ExitComparison(
        gateway: widget.gateway,
        request: draft.request(check: true),
      ),
    );
  }

  Future<void> tryDraft() => task(() async {
    if (!draft.dirty || conflict || trialDeadline > 0) return;
    final Json preview = await widget.gateway.post(
      '/flowlens/config',
      draft.request(check: true),
    );
    if (!mounted) return;
    draft.checked = true;
    var seconds = 60;
    final duration = await showDialog<int>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, update) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(14),
          title: const Text('限时试运行'),
          content: SizedBox(
            width: 470,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${_miModes[preview['mode']]} · ${_maps(preview['proxy-groups']).length} 个策略组 · ${_strings(preview['rules']).length} 条规则',
                  style: TextStyle(color: context.fl.primary),
                ),
                space,
                const Text(
                  '将立即更换分流和 DNS，部分连接可能需要重建。倒计时内可保留或回退，超时或退出后恢复原配置。试运行期间暂停订阅刷新和配置修改。',
                ),
                space,
                Wrap(
                  spacing: 6,
                  children: [
                    for (final n in [30, 60, 120, 300])
                      ChoiceChip(
                        label: Text(n < 60 ? '$n 秒' : '${n ~/ 60} 分钟'),
                        selected: n == seconds,
                        onSelected: (_) => update(() => seconds = n),
                      ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, seconds),
              child: const Text('开始试运行'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || duration == null) return;
    final Json active = await widget.gateway.post('/flowlens/config', {
      ...draft.request(check: false),
      'trialSeconds': duration,
    });
    draft.trial = active;
    if (mounted) await widget.onApplied();
  });

  Future<void> finishTrial(bool keep) => task(() async {
    try {
      final Json active = await widget.gateway.post('/flowlens/config', {
        'revision': cfg['revision'],
        'trialUntil': trialDeadline,
        'trialAction': keep ? 'keep' : 'revert',
      });
      syncActive(active, discard: keep);
      if (!mounted) return;
      widget.notify(keep ? '已保留配置' : '已恢复原配置');
    } catch (_) {
      // An expired trial or failed save may already have restored the active
      // profile while the normal status refresh was blocked by this task.
      if (mounted) {
        final Json active = await widget.gateway.read('/flowlens/config');
        if (mounted) syncActive(active);
      }
      rethrow;
    } finally {
      if (mounted) await widget.onApplied();
    }
  });

  Future<void> restoreSelected() async {
    if (draft.dirty) {
      widget.notify('请先应用或放弃草稿，再还原指定覆盖项');
      return;
    }
    final selected = <String>{};
    final keys = _strings(cfg['overrides']);
    final accepted = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, update) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(14),
          title: const Text('按项还原'),
          content: SizedBox(
            width: 470,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '勾选要恢复来源设置的项目。未勾选的本地修改继续生效。若移除节点或策略组，请同时处理相关规则。',
                  style: context.fl.compact,
                ),
                for (final k in keys)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: selected.contains(k),
                    title: Text(_miName(k)),
                    onChanged: (v) => update(() {
                      if (v == true) {
                        selected.add(k);
                      } else {
                        selected.remove(k);
                      }
                    }),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: selected.isEmpty ? null : () => Navigator.pop(c, true),
              child: const Text('预检还原'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || accepted != true) return;
    await task(() async {
      final request = {
        'revision': cfg['revision'],
        'restore': selected.toList(),
      };
      final Json preview = await widget.gateway.post('/flowlens/config', {
        ...request,
        'checkOnly': true,
      });
      if (!mounted ||
          !await widget.confirm(
            '应用还原结果？',
            '将还原${selected.map(_miName).join('、')}。还原后保留 ${_strings(preview['overrides']).length} 项本地覆盖，应用前会保存历史版本。',
            '还原并应用',
          )) {
        return;
      }
      draft.replace(await widget.gateway.post('/flowlens/config', request));
      if (mounted) await widget.onApplied();
    });
  }

  Future<void> undoProfile() async {
    if (draft.dirty) {
      widget.notify('请先处理草稿，再回退上一版');
      return;
    }
    final Json undo = cfg['undo'];
    final body = {
      'id': cfg['profileId'],
      'snapshot': undo['snapshot'],
      'revision': undo['revision'],
    };
    if (!await widget.confirm(
          '回退上一版？',
          '撤销最近一次「${undo['reason']}」，立即恢复上一份配置。当前内容会存入版本历史。',
          '回退并应用',
        ) ||
        !mounted) {
      return;
    }
    await task(() async {
      await widget.gateway.post('/flowlens/library', {
        'action': 'rollback',
        ...body,
      });
      draft.replace(await widget.gateway.read('/flowlens/config'));
      if (mounted) await widget.onApplied();
    });
  }
}

class _TrialBar extends StatefulWidget {
  const _TrialBar({
    required this.deadline,
    required this.busy,
    required this.finish,
    required this.expired,
  });
  final int deadline;
  final bool busy;
  final Future<void> Function(bool) finish;
  final Future<void> Function() expired;
  @override
  State<_TrialBar> createState() => _TrialBarState();
}

class _TrialBarState extends State<_TrialBar> {
  Timer? timer;
  int get left =>
      ((widget.deadline - DateTime.now().millisecondsSinceEpoch) / 1000)
          .ceil()
          .clamp(0, 300);
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (left == 0 && !widget.busy) {
        unawaited(widget.expired());
      }
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Material(
    color: context.fl.nav,
    child: Padding(
      padding: const EdgeInsets.all(10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              left > 0 ? '试运行 · 剩余 $left 秒' : '正在恢复原配置…',
              style: TextStyle(color: context.fl.primary, fontSize: 13),
            ),
          ),
          TextButton(
            onPressed: widget.busy || left == 0
                ? null
                : () => widget.finish(false),
            child: const Text('立即回退'),
          ),
          FilledButton(
            onPressed: widget.busy || left == 0
                ? null
                : () => widget.finish(true),
            child: const Text('保留'),
          ),
        ],
      ),
    ),
  );
}

class _ExitComparison extends StatefulWidget {
  const _ExitComparison({required this.gateway, required this.request});
  final Gateway gateway;
  final Json request;
  @override
  State<_ExitComparison> createState() => _ExitComparisonState();
}

class _ExitComparisonState extends State<_ExitComparison> {
  String input = '', issue = '';
  List<Json> rows = [];
  List<String> hosts = [];
  bool busy = false;
  Future<void> run() async {
    final targets = input
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();
    if (targets.isEmpty ||
        targets.length > 8 ||
        targets.any(
          (s) => s.length > 253 || RegExp(r'[\s/@#?&=\\]').hasMatch(s),
        )) {
      setState(() => issue = '请输入 1 至 8 个域名或 IP，不含路径和端口。');
      return;
    }
    setState(() {
      busy = true;
      issue = '';
      rows = [];
    });
    try {
      final Json result = await widget.gateway.post('/flowlens/config', {
        ...widget.request,
        'compare': [
          for (final host in targets)
            {'host': host, 'port': 443, 'network': 'tcp'},
        ],
      });
      if (mounted) {
        setState(() {
          hosts = targets;
          rows = _maps(result['comparison']);
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => issue = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    insetPadding: const EdgeInsets.all(14),
    title: const Text('出口对比'),
    content: SizedBox(
      width: 560,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '每行一个域名或 IP，最多 8 个。按 TCP 443 离线模拟，不连接目标或查询 DNS。',
            style: context.fl.compact,
          ),
          space,
          TextField(
            enabled: !busy,
            minLines: 2,
            maxLines: 6,
            autocorrect: false,
            enableSuggestions: false,
            onChanged: (v) => setState(() {
              input = v;
              rows = [];
              issue = '';
            }),
            decoration: const InputDecoration(
              labelText: '对比目标',
              hintText: 'example.com\n192.168.1.1',
            ),
          ),
          if (issue.isNotEmpty)
            Text(issue, style: TextStyle(color: context.fl.danger)),
          if (busy) const LinearProgressIndicator(),
          for (int i = 0; i < rows.length && i < hosts.length; i++) ...[
            space,
            divider,
            space,
            Text(hosts[i], style: const TextStyle(fontWeight: FontWeight.w600)),
            Text(
              '当前   ${_traceChain(rows[i]['before'])}',
              style: context.fl.compact,
            ),
            Text(
              '草稿   ${_traceChain(rows[i]['after'])}',
              style: TextStyle(color: context.fl.primary),
            ),
            if (rows[i]['before']['complete'] == false ||
                rows[i]['after']['complete'] == false)
              Text('有动态条件或提供器依赖，请以实际新连接为准。', style: context.fl.compact),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
      FilledButton(onPressed: busy ? null : run, child: const Text('开始对比')),
    ],
  );
}
