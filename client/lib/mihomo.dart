part of 'main.dart';

const _miGroups = 'proxy-groups';
const _defaultTestUrl = 'https://www.gstatic.com/generate_204';
const _miSections = ['概览', '节点', '策略组', '规则', 'DNS', '网络', '应用分流'];
const _miNames = {
  _appPolicies: '应用分流',
  'follow': '订阅更新策略',
  'local-proxies': '本地节点',
  'rule-providers': '本地规则集',
  _miGroups: '策略组',
  'rules': '分流规则',
  'mode': '分流模式',
  'dns': 'DNS',
  'ipv6': 'IPv6',
  'unified-delay': '统一延迟',
  'tcp-concurrent': 'TCP 并发',
};
const _miModes = {'rule': '规则', 'global': '全局代理', 'direct': '全部直连'};
const _miTypes = {
  'select': '手动选择',
  'url-test': '自动测速',
  'fallback': '故障转移',
  'load-balance': '负载均衡',
};
const _miDns = {
  'nameserver': '主解析服务器',
  'default-nameserver': '引导解析服务器',
  'proxy-server-nameserver': '代理节点解析',
  'fallback': '备用解析服务器',
};

List<String> _strings(dynamic v) => (v as List? ?? []).cast<String>();
List<Json> _maps(dynamic v) => (v as List? ?? []).cast<Json>();
String _miName(String s) =>
    _miNames[s] ?? _miDns[s.replaceFirst('dns.', '')] ?? s;

extension _MihomoView on _Desk {
  Widget mihomoProfiles() => _Mihomo(
    gateway: local!,
    delays: speeds,
    draft: mihomoDraft,
    revision: status['libraryRevision'],
    trialDeadline: status['trialUntil'] ?? 0,
    notice: status['subscriptionNotice'],
    confirm: confirm,
    notify: notify,
    mode: status['mode']?.toString().toLowerCase(),
    source: (subscription) => editProfile(subscription: subscription),
    onNodes: () => selectPage(1),
    onApplied: () async {
      speeds.clear();
      nodes = {};
      await refresh(force: true);
    },
  );
}

// Keep unsaved work within this workbench, independently of periodic status polls.
class _MihomoDraft {
  Json? trial;
  Json? base;
  // Re-running the guide can replace its own untouched draft, never a group
  // imported from a subscription, applied earlier or edited by hand.
  Json? quickGroup;
  _QuickRoute quickTemplate = _QuickRoute.lan;
  String quickTargets = '';
  // The kernel rewrites references when a group is renamed. Preview the
  // updated labels without freezing the subscription's rules as an override.
  List<String>? renamedRules;
  final Json changes = {};
  bool checked = false;
  int tab = 0;
  bool get dirty => changes.isNotEmpty;
  Json get values => {
    ...?base,
    ...changes,
    'dns': {...?(base?['dns'] as Json?), ...?(changes['dns'] as Json?)},
  };
  void replace(Json latest) {
    trial = null;
    base = latest;
    changes.clear();
    quickGroup = null;
    quickTemplate = _QuickRoute.lan;
    quickTargets = '';
    renamedRules = null;
    checked = false;
  }

  void edit(String key, dynamic value) {
    checked = false;
    if (key == 'rules') renamedRules = null;
    if (jsonEncode(base?[key]) == jsonEncode(value)) {
      changes.remove(key);
    } else {
      changes[key] = value;
    }
  }

  void updateDns(Json values) {
    final changed = Json.of(changes['dns'] ?? <String, dynamic>{});
    for (final field in values.entries) {
      if (jsonEncode(base?['dns']?[field.key]) == jsonEncode(field.value)) {
        changed.remove(field.key);
      } else {
        changed[field.key] = field.value;
      }
    }
    checked = false;
    if (changed.isEmpty) {
      changes.remove('dns');
    } else {
      changes['dns'] = changed;
    }
  }

  Json request({required bool check, bool reset = false}) => {
    'revision': base!['revision'],
    'checkOnly': check,
    'changes': reset
        ? <String, dynamic>{}
        : (Json.of(changes)..remove('follow')),
    if (!reset && changes.containsKey('follow')) 'follow': changes['follow'],
    if (reset) 'reset': true,
  };
}

class _Mihomo extends StatefulWidget {
  const _Mihomo({
    required this.gateway,
    this.revision,
    required this.trialDeadline,
    this.notice,
    required this.delays,
    required this.draft,
    required this.source,
    required this.confirm,
    required this.notify,
    required this.mode,
    required this.onNodes,
    required this.onApplied,
  });
  final Gateway gateway;
  final String? revision;
  final int trialDeadline;
  final Json? notice;
  final Map<String, int> delays;
  final _MihomoDraft draft;
  final String? mode;
  final Future<void> Function(bool) source;
  final Future<bool> Function(String, String, String) confirm;
  final ValueChanged<String> notify;
  final VoidCallback onNodes;
  final Future<void> Function() onApplied;
  @override
  State<_Mihomo> createState() => _MihomoState();
}

class _MihomoState extends State<_Mihomo> with SingleTickerProviderStateMixin {
  _MihomoDraft get draft => widget.draft;
  Json get cfg => draft.trial ?? draft.values;
  int get trialDeadline => cfg['trialUntil'] ?? 0;
  List<Json> get groups => _maps(cfg[_miGroups]);
  List<Json> get proxies => [...localNodes, ..._maps(cfg['proxies'])];
  List<Json> get providers => [
    ..._maps(cfg['providers']),
    for (final set in localSets)
      <String, dynamic>{
        'kind': 'rule',
        'type': set['type'],
        'name': set['name'],
        'interval': set['interval'],
      },
  ];
  List<String> get rules => draft.renamedRules ?? _strings(cfg['rules']);
  List<String> get targets => [
    'DIRECT',
    'REJECT',
    for (final p in [...groups, ...proxies]) p['name'],
  ];
  late final tabs = TabController(
    length: _miSections.length,
    vsync: this,
    initialIndex: draft.tab,
  );
  bool busy = false, conflict = false;
  String issue = '', filter = '';
  String? loadedRevision;
  int? badRow, badTab;
  final search = TextEditingController();
  final listScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    tabs.addListener(() {
      if (tabs.index == draft.tab) return;
      setState(() {
        draft.tab = tabs.index;
        filter = '';
        search.clear();
        if (listScroll.hasClients) listScroll.jumpTo(0);
      });
    });
    reload();
  }

  @override
  void dispose() {
    listScroll.dispose();
    search.dispose();
    tabs.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _Mihomo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!busy &&
        ((widget.revision != null && loadedRevision != widget.revision) ||
            oldWidget.trialDeadline != widget.trialDeadline)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            !busy &&
            ModalRoute.isCurrentOf(context) != false &&
            (loadedRevision != widget.revision ||
                trialDeadline != widget.trialDeadline)) {
          unawaited(reload());
        }
      });
    }
  }

  void clearIssue() {
    issue = '';
    badRow = null;
    badTab = null;
  }

  void mutate(VoidCallback fn) {
    setState(() {
      clearIssue();
      fn();
    });
  }

  void locate(String message) {
    final lower = message.toLowerCase();
    if (lower.contains('配置已变更')) {
      conflict = true;
    } else if (lower.contains('应用分流')) {
      badTab = 6;
    } else if (lower.contains('proxies[')) {
      badTab = 1;
    } else if (lower.contains('dns')) {
      badTab = 4;
    } else if (lower.contains(_miGroups) ||
        lower.contains('代理组') ||
        lower.contains('策略组')) {
      badTab = 2;
    } else if (lower.contains('rules') || lower.contains('规则')) {
      badTab = 3;
    }
    final index = RegExp(r'(?:rules|proxy-groups)\[(\d+)\]').firstMatch(lower);
    final ordinal = RegExp(r'第\s*(\d+)\s*(条规则|个代理组|个策略组)').firstMatch(lower);
    if (index != null) {
      badRow = int.parse(index[1]!);
    } else if (ordinal != null) {
      badRow = int.parse(ordinal[1]!) - 1;
    }
  }

  void goToIssue() {
    if (badTab == null) return;
    tabs.animateTo(badTab!);
    final n = badRow;
    if (n == null || n < 0) return;
    if (badTab == 3 && n < rules.length) {
      editRule(n);
    }
    if (badTab == 2 && n < groups.length) {
      editGroup(n);
    }
  }

  Future<void> task(Future<void> Function() action) async {
    if (!mounted || busy || widget.gateway.remote) return;
    setState(() {
      busy = true;
      clearIssue();
    });
    try {
      await action();
    } catch (e) {
      if (!mounted) return;
      issue = e.toString().replaceFirst('Exception: ', '');
      draft.checked = false;
      locate(issue);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> reload({bool discard = false}) => task(() async {
    final previousRevision = loadedRevision;
    loadedRevision = widget.revision;
    final Json latest = await widget.gateway.read('/flowlens/config');
    if (!mounted) return;
    // A background refresh must not replace the list a dialog is editing.
    if (!discard &&
        draft.base != null &&
        ModalRoute.isCurrentOf(context) == false) {
      loadedRevision = previousRevision;
      return;
    }
    syncActive(latest, discard: discard);
  });

  void syncActive(Json latest, {bool discard = false}) {
    if ((latest['trialUntil'] ?? 0) > 0) {
      draft.trial = latest;
      draft.base ??= latest;
      return;
    }
    draft.trial = null;
    if (draft.dirty && !discard) {
      conflict = draft.base?['revision'] != latest['revision'];
      return;
    }
    draft.replace(latest);
    conflict = false;
  }

  Future<void> discard() async {
    if (draft.dirty &&
        !await widget.confirm('放弃未应用的修改？', '重新载入当前配置，已应用的设置不受影响。', '重新载入')) {
      return;
    }
    await reload(discard: true);
  }

  Future<void> importFile() async {
    if (busy || widget.gateway.remote) return;
    final changed = await _importProfileFile(
      context,
      widget.gateway,
      hasDraft: draft.dirty,
    );
    if (!mounted || !changed) return;
    await reload(discard: true);
    if (mounted) await widget.onApplied();
  }

  Future<void> source(bool subscription) async {
    if (draft.dirty &&
        !await widget.confirm(
          '切换配置来源？',
          '新配置生效后会丢弃这些未应用的修改。取消导入会保留草稿。',
          '继续',
        )) {
      return;
    }
    if (!mounted) return;
    final old = draft.base?['revision'];
    await widget.source(subscription);
    if (!mounted) return;
    await task(() async {
      final Json latest = await widget.gateway.read('/flowlens/config');
      if (!mounted) return;
      if (!draft.dirty || old != latest['revision']) draft.replace(latest);
      conflict = false;
    });
  }

  Future<void> submit({
    bool preview = false,
    bool reset = false,
  }) => task(() async {
    final api = widget.gateway;
    final Json data = await api.post(
      '/flowlens/config',
      draft.request(check: true, reset: reset),
    );
    if (!mounted) return;
    if (!reset) draft.checked = true;
    if (preview) return;
    final reason = reset
        ? '将清除应用分流、抓包名单、其他本地覆盖和未应用的草稿，恢复配置来源中的设置。已保存的 ${_maps(draft.base?['local-proxies']).length} 个本地节点和 ${_maps(draft.base?['rule-providers']).length} 个本地规则集也将移除。'
        : '将更新${draft.changes.keys.map(_miName).join('、')}。';
    final summary =
        '${_miModes[data['mode']] ?? data['mode']} · ${_maps(data[_miGroups]).length} 个策略组 · ${_strings(data['rules']).length} 条规则';
    setState(() => busy = false);
    if (!await widget.confirm(
      reset ? '恢复来源设置？' : '预检通过，应用修改？',
      '$summary\n\n$reason${data['subscription'] == true ? '\n保留现有订阅地址。' : ''}\n正在使用的连接可能需要重建。',
      reset ? '恢复设置' : '确认应用',
    )) {
      return;
    }
    if (!mounted) return;
    setState(() => busy = true);
    final current = draft;
    final Json active = await api.post(
      '/flowlens/config',
      current.request(check: false, reset: reset),
    );
    current.replace(active);
    if (!mounted) return;
    conflict = false;
    widget.notify('Mihomo 配置已生效');
    await widget.onApplied();
  });

  @override
  Widget build(BuildContext context) {
    final ready = draft.base != null;
    final notice = widget.notice;
    final otherCount = notice?['others'] as int? ?? 0;
    final message = [
      if ((notice?['message'] ?? '') != '') notice!['message'],
      if (otherCount > 0) '其他 $otherCount 份订阅需关注',
    ].join('  ·  ');
    return LayoutBuilder(
      builder: (context, size) {
        final narrow = size.maxWidth < 650;
        final pad = narrow ? 12.0 : 22.0;
        return Column(
          children: [
            if (busy && ModalRoute.isCurrentOf(context) != false)
              const LinearProgressIndicator(minHeight: 2),
            if (ready)
              Material(
                color: context.fl.nav,
                child: TabBar(
                  controller: tabs,
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  labelPadding: EdgeInsets.symmetric(
                    horizontal: narrow ? 13 : 18,
                  ),
                  dividerColor: context.fl.border,
                  labelColor: context.fl.primary,
                  unselectedLabelColor: context.fl.muted,
                  tabs: [for (final s in _miSections) Tab(text: s, height: 46)],
                ),
              ),
            if (message.isNotEmpty && ready)
              Material(
                color: context.fl.warningFill,
                child: ListTile(
                  leading: Icon(
                    Icons.notifications_active_outlined,
                    color: context.fl.warning,
                    size: 20,
                  ),
                  title: Text(message, style: const TextStyle(fontSize: 13)),
                  dense: true,
                  trailing: const Icon(Icons.chevron_right, size: 19),
                  onTap: busy || trialDeadline > 0 ? null : openLibrary,
                ),
              ),
            if (conflict || issue.isNotEmpty)
              Container(
                padding: EdgeInsets.symmetric(horizontal: pad, vertical: 8),
                color: context.fl.dangerFill,
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline,
                      color: context.fl.danger,
                      size: 20,
                    ),
                    gap,
                    Expanded(
                      child: Text(
                        conflict ? '配置来源已更新，请重新载入后再编辑。' : issue,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    if (badTab != null)
                      TextButton(onPressed: goToIssue, child: const Text('定位')),
                    if (conflict)
                      TextButton(onPressed: discard, child: const Text('重新载入'))
                    else
                      IconButton(
                        tooltip: '错误详情',
                        onPressed: () => showDialog<void>(
                          context: context,
                          builder: (c) => AlertDialog(
                            title: const Text('配置提示'),
                            scrollable: true,
                            content: SelectableText(issue),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(c),
                                child: const Text('关闭'),
                              ),
                            ],
                          ),
                        ),
                        icon: const Icon(Icons.info_outline, size: 18),
                      ),
                  ],
                ),
              ),
            Expanded(
              child: AbsorbPointer(
                absorbing: busy || trialDeadline > 0,
                child: !ready
                    ? (busy
                          ? const Center(child: CircularProgressIndicator())
                          : empty(
                              Icons.tune,
                              '暂时无法读取配置',
                              '可以重新载入，也可以导入配置文件、订阅或粘贴 YAML。',
                              action: Wrap(
                                alignment: WrapAlignment.center,
                                children: [
                                  TextButton(
                                    onPressed: reload,
                                    child: const Text('重新载入'),
                                  ),
                                  ...sourceActions(),
                                ],
                              ),
                            ))
                    : Padding(
                        padding: EdgeInsets.symmetric(horizontal: pad),
                        child: switch (draft.tab) {
                          1 => nodes(),
                          2 => ordered(true),
                          3 => ordered(false),
                          4 => dns(),
                          5 => network(),
                          6 => applicationPage(),
                          _ => overview(),
                        },
                      ),
              ),
            ),
            if (ready && trialDeadline > 0)
              _TrialBar(
                deadline: trialDeadline,
                busy: busy,
                finish: finishTrial,
                expired: reload,
              )
            else if (ready) ...[
              divider,
              Container(
                color: context.fl.nav,
                padding: EdgeInsets.symmetric(horizontal: pad, vertical: 9),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            draft.dirty
                                ? draft.checked
                                      ? '预检通过 · 待应用'
                                      : '${draft.changes.length} 项待应用'
                                : draft.checked
                                ? '预检通过'
                                : '当前配置',
                            style: TextStyle(
                              fontSize: 13,
                              color: draft.dirty
                                  ? context.fl.primary
                                  : context.fl.muted,
                            ),
                          ),
                          if (!narrow)
                            Text(
                              draft.dirty
                                  ? draft.changes.keys.map(_miName).join(' · ')
                                  : '先预检，再应用到本机。',
                              style: context.fl.compact,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: draft.dirty ? '放弃草稿' : '重新载入',
                      onPressed: busy ? null : discard,
                      icon: Icon(
                        draft.dirty ? Icons.undo : Icons.refresh,
                        size: 19,
                      ),
                    ),
                    TextButton(
                      onPressed: busy || conflict
                          ? null
                          : () => submit(preview: true),
                      child: const Text('预检'),
                    ),
                    if (draft.dirty)
                      if (narrow)
                        IconButton(
                          tooltip: '限时试运行',
                          onPressed: busy || conflict ? null : tryDraft,
                          icon: const Icon(Icons.timer_outlined, size: 18),
                        )
                      else
                        TextButton(
                          onPressed: busy || conflict ? null : tryDraft,
                          child: const Text('试运行'),
                        ),
                    FilledButton(
                      onPressed: busy || conflict || !draft.dirty
                          ? null
                          : submit,
                      child: Text(narrow ? '应用' : '应用修改'),
                    ),
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  List<Widget> sourceActions() => [
    FilledButton.icon(
      onPressed: () => source(true),
      icon: const Icon(Icons.add_link, size: 18),
      label: Text(cfg['subscription'] == true ? '更新订阅' : '导入订阅'),
    ),
    if (!widget.gateway.remote)
      OutlinedButton.icon(
        onPressed: importFile,
        icon: const Icon(Icons.file_open_outlined, size: 18),
        label: const Text('导入文件'),
      ),
    OutlinedButton.icon(
      onPressed: openLibrary,
      icon: const Icon(Icons.folder_open, size: 18),
      label: const Text('配置库'),
    ),
    OutlinedButton.icon(
      onPressed: () => source(false),
      icon: const Icon(Icons.code, size: 18),
      label: const Text('高级 YAML'),
    ),
  ];

  Future<void> quickSetup() async {
    final sourceCount = providers.where((p) => p['kind'] == 'proxy').length;
    if (proxies.isEmpty && sourceCount == 0) {
      final choice = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          scrollable: true,
          title: const Text('先导入代理节点'),
          content: const Text(
            '快速配置需要至少一个节点或节点提供方。可以手动添加本地节点、导入文件、导入订阅或粘贴 YAML。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(c, 'local'),
              child: const Text('手动添加'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(c, 'yaml'),
              child: const Text('高级 YAML'),
            ),
            if (!widget.gateway.remote)
              TextButton(
                onPressed: () => Navigator.pop(c, 'file'),
                child: const Text('导入文件'),
              ),
            FilledButton(
              onPressed: () => Navigator.pop(c, 'subscription'),
              child: const Text('导入订阅'),
            ),
          ],
        ),
      );
      if (!mounted || choice == null) return;
      if (choice == 'local') {
        await editNode();
        if (mounted && proxies.isNotEmpty) await quickSetup();
      } else if (choice == 'file') {
        await importFile();
      } else {
        await source(choice == 'subscription');
      }
      return;
    }
    final previous = groups.indexWhere((g) => identical(g, draft.quickGroup));
    final names = {
      ...targets,
      for (final p in providers) p['name'],
      for (final g in _maps(draft.base?[_miGroups])) g['name'],
    };
    const prefix = 'FlowLens 快速策略';
    String name = prefix;
    if (previous >= 0) {
      name = groups[previous]['name'];
    } else {
      for (int suffix = 2; names.contains(name); suffix++) {
        name = '$prefix $suffix';
      }
    }
    var selection = previous < 0
        ? 'select'
        : groups[previous]['type'] as String;
    var template = previous < 0 ? _QuickRoute.lan : draft.quickTemplate;
    final inputs = <_QuickRoute, String>{
      if (previous >= 0) template: draft.quickTargets,
      _QuickRoute.custom: rules.isEmpty ? 'MATCH,$name' : rules.join('\n'),
    };
    String entries() => inputs[template] ?? '';
    String? error;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, update) => AlertDialog(
          insetPadding: const EdgeInsets.all(14),
          scrollable: true,
          title: const Text('快速配置'),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${proxies.length} 个节点 · $sourceCount 个节点提供方',
                  style: context.fl.compact.copyWith(color: context.fl.primary),
                ),
                Text(
                  '自动收集全部节点和提供方。同一订阅更新时，组成员随之更新。',
                  style: context.fl.compact,
                ),
                heading('1  如何选择出口'),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final key in ['select', 'url-test', 'fallback'])
                      ChoiceChip(
                        label: Text(_miTypes[key]!),
                        selected: selection == key,
                        onSelected: (_) => update(() => selection = key),
                      ),
                  ],
                ),
                space,
                Text(switch (selection) {
                  'select' => '应用后在「代理节点」手动选择出口。',
                  'url-test' => '按延迟自动选用节点，使用时每 5 分钟检测一次。',
                  _ => '优先使用排在前面的可用节点，故障时自动切换。',
                }, style: context.fl.compact),
                if (selection != 'select')
                  Text(
                    '检测地址为 www.gstatic.com/generate_204，可在策略组中修改。',
                    style: context.fl.compact,
                  ),
                heading('2  分流模板'),
                for (final option in _QuickRoute.values)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    minLeadingWidth: 20,
                    leading: Icon(
                      option == template
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      color: option == template
                          ? context.fl.primary
                          : context.fl.muted,
                    ),
                    title: Text(
                      option.title,
                      style: const TextStyle(fontSize: 14),
                    ),
                    subtitle: Text(option.detail, style: context.fl.compact),
                    onTap: () => update(() {
                      template = option;
                      error = null;
                    }),
                  ),
                if (template.usesList || template == _QuickRoute.custom) ...[
                  if (template == _QuickRoute.custom) ...[
                    Text(
                      '已填入当前规则。可用「$name」作目标，例如 MATCH,$name。隐藏的原始条目可保留或整行删除。',
                      style: context.fl.compact,
                    ),
                    space,
                  ],
                  KeyedSubtree(
                    key: ValueKey(template),
                    child: _multiInput(
                      template == _QuickRoute.custom
                          ? '自定义规则，每行一条'
                          : template.field,
                      entries(),
                      (v) => inputs[template] = v,
                      hint: template == _QuickRoute.custom
                          ? 'MATCH,$name'
                          : template.byApp
                          ? 'app.exe'
                          : 'example.com',
                    ),
                  ),
                  if (error != null)
                    Text(
                      error!,
                      style: context.fl.compact.copyWith(
                        color: context.fl.danger,
                      ),
                    ),
                  space,
                ],
                divider,
                space,
                Text(
                  '${previous >= 0 ? '更新未应用的' : '新建'}「$name」，${template.summary}。',
                  style: TextStyle(color: context.fl.primary),
                ),
                space,
                Text(
                  '草稿将切换为规则模式，替换现有 ${rules.length} 条规则。保留其他组与设置。预检并应用后才会生效。',
                  style: context.fl.compact,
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
              onPressed: () {
                final invalid = template.validate(entries());
                if (invalid != null) {
                  update(() => error = invalid);
                  return;
                }
                Navigator.pop(c, true);
              },
              child: const Text('生成草稿'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || accepted != true) return;
    final group = <String, dynamic>{
      'name': name,
      'type': selection,
      'include-all': true,
      'proxies': <String>[],
      'use': <String>[],
      if (selection != 'select') ...{
        'url': _defaultTestUrl,
        'interval': 300,
        'lazy': true,
      },
      if (selection == 'url-test') 'tolerance': 50,
    };
    final updated = groups.toList();
    if (previous < 0) {
      updated.add(group);
    } else {
      updated[previous] = group;
    }
    mutate(() {
      draft.quickGroup = group;
      draft.quickTemplate = template;
      draft.quickTargets = entries();
      draft.edit('mode', 'rule');
      draft.edit(_miGroups, updated);
      draft.edit('rules', template.generate(entries(), name));
    });
  }

  Widget overview() {
    final subscribed = cfg['subscription'] == true;
    final overrides = _strings(cfg['overrides']);
    return ListView(
      children: [
        space,
        Container(
          padding: const EdgeInsets.all(19),
          decoration: BoxDecoration(
            border: Border.all(color: context.fl.border),
            borderRadius: BorderRadius.circular(14),
            gradient: LinearGradient(
              colors: [context.fl.accentFill, context.fl.surface],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.layers_outlined,
                    color: context.fl.primary,
                    size: 22,
                  ),
                  gap,
                  Expanded(
                    child: Text(
                      (cfg['profileName'] ?? '').isEmpty
                          ? subscribed
                                ? '订阅配置'
                                : '本地配置'
                          : cfg['profileName'],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (subscribed)
                    Text(
                      cfg['auto'] == true ? '每 6 小时更新' : '手动更新',
                      style: context.fl.compact,
                    ),
                ],
              ),
              space,
              Text(
                subscribed
                    ? '配置页的修改作为本地覆盖保留，更新同一订阅时继续生效。'
                    : proxies.isEmpty && providers.isEmpty
                    ? '当前没有代理节点。点快速配置可手动添加节点，或直接导入 Clash 订阅和 YAML。'
                    : '编辑策略组和规则来指定不同应用、网站的网络出口。',
                style: TextStyle(
                  color: context.fl.text,
                  fontSize: 13,
                  height: 1.5,
                ),
              ),
              space,
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: quickSetup,
                    icon: const Icon(Icons.auto_fix_high, size: 18),
                    label: const Text('快速配置'),
                  ),
                  OutlinedButton.icon(
                    onPressed: inspectDraft,
                    icon: const Icon(Icons.fact_check_outlined, size: 18),
                    label: const Text('配置体检'),
                  ),
                  OutlinedButton.icon(
                    onPressed: simulateDraft,
                    icon: const Icon(Icons.alt_route, size: 18),
                    label: const Text('分流模拟'),
                  ),
                  ...sourceActions(),
                  TextButton.icon(
                    onPressed: setupGuide,
                    icon: const Icon(Icons.explore_outlined, size: 17),
                    label: const Text('配置向导'),
                  ),
                  if (draft.dirty)
                    TextButton.icon(
                      onPressed: compareExits,
                      icon: const Icon(Icons.compare_arrows, size: 17),
                      label: const Text('出口对比'),
                    ),
                  if (cfg['undo'] is Json)
                    TextButton.icon(
                      onPressed: undoProfile,
                      icon: const Icon(Icons.restore, size: 17),
                      label: const Text('回退上一版'),
                    ),
                ],
              ),
              if (subscribed) ...[
                if (cfg['usage'] is Json)
                  _SubscriptionUsage(data: cfg['usage']),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('跟随订阅更新', style: TextStyle(fontSize: 14)),
                  subtitle: Text(
                    cfg['follow'] == true
                        ? '更新时合并来源的新规则、策略组和域名解析策略，保留本地修改。'
                        : '编辑过的规则、策略组和域名解析策略列表保持固定。',
                    style: context.fl.compact,
                  ),
                  value: cfg['follow'] == true,
                  onChanged: (v) => mutate(() => draft.edit('follow', v)),
                ),
              ],
              if (draft.quickGroup != null &&
                  groups.contains(draft.quickGroup)) ...[
                space,
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '${draft.quickGroup!['name']} · ${_miTypes[draft.quickGroup!['type']]}',
                      style: context.fl.compact.copyWith(
                        color: context.fl.primary,
                      ),
                    ),
                    TextButton(
                      onPressed: () => tabs.animateTo(3),
                      child: const Text('查看草稿规则'),
                    ),
                  ],
                ),
              ],
              if (overrides.isNotEmpty) ...[
                space,
                divider,
                Wrap(
                  spacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '本地覆盖 · ${overrides.map(_miName).join('、')}',
                      style: context.fl.compact,
                    ),
                    TextButton(
                      onPressed: restoreSelected,
                      child: const Text('按项还原'),
                    ),
                    TextButton(
                      onPressed: () => submit(reset: true),
                      child: const Text('恢复来源设置'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        space,
        Row(
          children: [
            for (final tile in [
              (1, proxies.length, '节点'),
              (2, groups.length, '策略组'),
              (3, rules.length, '分流规则'),
            ]) ...[
              if (tile.$1 != 1) gap,
              Expanded(
                child: Material(
                  color: context.fl.surface,
                  borderRadius: BorderRadius.circular(12),
                  child: InkWell(
                    onTap: () => tabs.animateTo(tile.$1),
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${tile.$2}',
                            style: const TextStyle(
                              fontSize: 23,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Row(
                            children: [
                              Expanded(
                                child: Text(tile.$3, style: context.fl.compact),
                              ),
                              Icon(
                                Icons.north_east,
                                color: context.fl.muted,
                                size: 14,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        heading('分流模式'),
        modeCard(),
        box([
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.apps_rounded, color: context.fl.primary),
            title: const Text('按应用分流与抓包'),
            subtitle: Text(
              '已配置 ${appRows.length} 个应用，${appRows.where((x) => x['capture'] == true).length} 个在抓包名单内',
              style: context.fl.compact,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => tabs.animateTo(6),
          ),
          divider,
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.hub_outlined, color: context.fl.primary),
            title: const Text('切换节点与测速'),
            subtitle: Text('查看当前生效的策略组，在手动组中选择出口。', style: context.fl.compact),
            trailing: const Icon(Icons.chevron_right),
            onTap: widget.onNodes,
          ),
          divider,
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.dns_outlined, color: context.fl.secondary),
            title: const Text('DNS 解析'),
            subtitle: Text(
              cfg['dns']['enable'] == true
                  ? '已启用 · ${cfg['dns']['enhanced-mode']}'
                  : '使用系统解析',
              style: context.fl.compact,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => tabs.animateTo(4),
          ),
        ]),
      ],
    );
  }

  Widget modeCard() => box([
    Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final m in _miModes.entries)
          ChoiceChip(
            label: Text(m.value),
            selected: cfg['mode'] == m.key,
            onSelected: (_) => mutate(() => draft.edit('mode', m.key)),
          ),
      ],
    ),
    space,
    Text(switch (cfg['mode']) {
      'global' => '所有连接使用 GLOBAL 策略组。请在代理节点页选择出口。',
      'direct' => '所有连接直接访问目标，跳过分流规则。',
      _ => '按顺序匹配规则，使用第一条命中的策略。',
    }, style: context.fl.compact),
    if (widget.mode != null && widget.mode != cfg['mode'])
      Text(
        '运行中 · ${_miModes[widget.mode] ?? widget.mode}',
        style: context.fl.compact.copyWith(color: context.fl.secondary),
      ),
  ]);

  Widget filterBar(String hint) => TextField(
    controller: search,
    onChanged: (v) => setState(() => filter = v.trim().toLowerCase()),
    decoration: InputDecoration(
      prefixIcon: const Icon(Icons.search, size: 20),
      hintText: hint,
      suffixIcon: filter.isEmpty
          ? null
          : IconButton(
              onPressed: () => setState(() {
                filter = '';
                search.clear();
              }),
              icon: const Icon(Icons.close, size: 17),
            ),
    ),
  );

  Widget nodes() {
    final entries =
        [
              for (final p in proxies) (p, false),
              for (final p in providers) (p, true),
            ]
            .where(
              (e) => '${e.$1['name']} ${e.$1['type']} ${e.$1['server']}'
                  .toLowerCase()
                  .contains(filter),
            )
            .toList();
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: heading('节点与资源 · ${entries.length}')),
            TextButton.icon(
              onPressed: widget.onNodes,
              icon: const Icon(Icons.speed, size: 18),
              label: const Text('切换与测速'),
            ),
          ],
        ),
        Wrap(
          spacing: 8,
          children: [
            FilledButton.icon(
              onPressed: () => editNode(),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('本地节点'),
            ),
            OutlinedButton.icon(
              onPressed: importNodes,
              icon: const Icon(Icons.content_paste, size: 18),
              label: const Text('批量导入'),
            ),
            IconButton(
              tooltip: Gateway.mobileHost ? '扫码导入节点' : '从二维码图片导入',
              icon: const Icon(Icons.qr_code_scanner),
              onPressed: () => importNodes(qr: true),
            ),
          ],
        ),
        space,
        filterBar('搜索名称、协议或服务器'),
        space,
        Expanded(
          child: entries.isEmpty
              ? empty(
                  Icons.hub_outlined,
                  filter.isEmpty ? '暂无节点' : '没有匹配项',
                  filter.isEmpty
                      ? '支持分享链接、Base64 订阅内容、二维码和 Clash 节点列表。'
                      : '请更换搜索词。',
                  action: filter.isEmpty
                      ? Wrap(spacing: 8, children: sourceActions())
                      : null,
                )
              : ListView.separated(
                  itemCount: entries.length,
                  separatorBuilder: (_, _) => divider,
                  itemBuilder: (_, i) {
                    final (p, provider) = entries[i];
                    final local = !provider && localNodes.contains(p);
                    final label = provider
                        ? (p['kind'] == 'rule' ? '规则集' : '节点提供方')
                        : p['type'].toString().toUpperCase();
                    final desc = provider
                        ? '${p['type']}${(p['interval'] ?? 0) > 0 ? ' · 每 ${p['interval']} 秒刷新' : ''}'
                        : '${_nodeDisplayName(p['server'] ?? '—')}${p['port'] == null ? '' : ':${p['port']}'}';
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        provider ? Icons.source_outlined : Icons.dns_outlined,
                        size: 20,
                        color: provider
                            ? context.fl.secondary
                            : context.fl.primary,
                      ),
                      title: Text(
                        _nodeDisplayName(p['name']),
                        style: const TextStyle(fontSize: 14),
                      ),
                      subtitle: Text(
                        local ? '本地 · $label · $desc' : desc,
                        style: context.fl.compact,
                      ),
                      onTap: local ? () => editNode(p) : null,
                      trailing: local
                          ? PopupMenuButton<String>(
                              tooltip: '管理本地节点',
                              onSelected: (v) =>
                                  v == 'edit' ? editNode(p) : deleteNode(p),
                              itemBuilder: (_) => [
                                PopupMenuItem(value: 'edit', child: Text('编辑')),
                                PopupMenuItem(
                                  value: 'delete',
                                  child: Text(
                                    '删除',
                                    style: TextStyle(color: context.fl.danger),
                                  ),
                                ),
                              ],
                            )
                          : Text(
                              label,
                              style: context.fl.compact.copyWith(
                                color: context.fl.secondary,
                              ),
                            ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  void move(bool isGroup, int from, int to) {
    if (from == to) return;
    final list = isGroup ? groups.toList() : rules.toList();
    list.insert(to, list.removeAt(from));
    mutate(() => draft.edit(isGroup ? _miGroups : 'rules', list));
  }

  Future<void> remove(bool isGroup, int index) async {
    final title = isGroup ? '删除策略组？' : '删除第 ${index + 1} 条规则？';
    final desc = isGroup
        ? '${groups[index]['name']}\n请同时修改引用该组的规则和其他策略组。'
        : rules[index];
    if (!await widget.confirm(title, desc, '从草稿删除') || !mounted) return;
    mutate(
      () => draft.edit(
        isGroup ? _miGroups : 'rules',
        isGroup
            ? (groups.toList()..removeAt(index))
            : (rules.toList()..removeAt(index)),
      ),
    );
  }

  Future<void> editGroup([int? index]) async {
    final result = await showDialog<Json>(
      context: context,
      builder: (_) => _GroupEditor(
        original: index == null ? null : groups[index],
        groups: groups,
        proxies: proxies,
        providers: providers,
      ),
    );
    if (!mounted || result == null) return;
    final updated = groups.toList();
    mutate(() {
      if (index == null) {
        updated.add(result);
      } else {
        final String old = updated[index]['name'];
        final String name = result['name'];
        updated[index] = result;
        if (old != name) {
          for (var i = 0; i < updated.length; i++) {
            final p = _strings(updated[i]['proxies']);
            if (p.contains(old)) {
              updated[i] = {
                ...updated[i],
                'proxies': [for (final a in p) a == old ? name : a],
              };
            }
          }
          if (appRows.any((row) => row['target'] == old)) {
            draft.edit(_appPolicies, <Json>[
              for (final row in appRows)
                row['target'] == old ? {...row, 'target': name} : row,
            ]);
          }
          final revised = rules.toList();
          var touched = false;
          for (var i = 0; i < revised.length; i++) {
            final r = revised[i].split(',');
            if (r.first.trim().toUpperCase() == 'SUB-RULE') continue;
            var target = r.length - 1;
            while (target > 1 &&
                const {'src', 'no-resolve'}.contains(r[target].trim())) {
              target--;
            }
            if (target >= 1 && r[target].trim() == old) {
              r[target] = name;
              revised[i] = r.join(',');
              touched = true;
            }
          }
          if (touched) {
            if (draft.changes.containsKey('rules')) {
              draft.edit('rules', revised);
            } else {
              draft.renamedRules = revised;
            }
          }
        }
      }
      draft.edit(_miGroups, updated);
    });
  }

  Future<void> editRule([int? index]) async {
    final value = await showDialog<String>(
      context: context,
      builder: (_) => _RuleEditor(
        original: index == null ? null : rules[index],
        targets: targets,
        sets: [
          for (final p in providers)
            if (p['kind'] == 'rule') p['name'],
        ],
      ),
    );
    if (value == null || !mounted) return;
    final list = rules.toList();
    if (index != null) {
      list[index] = value;
    } else {
      final last = list.indexWhere((r) => r.toUpperCase().startsWith('MATCH,'));
      list.insert(last < 0 ? list.length : last, value);
    }
    mutate(() => draft.edit('rules', list));
  }

  Widget ordered(bool isGroup) {
    final rows = isGroup ? groups : rules;
    final count = rows.length;
    final indices = filter.isEmpty
        ? null
        : [
            for (var i = 0; i < count; i++)
              if (rows[i].toString().toLowerCase().contains(filter)) i,
          ];
    void edit(int index) {
      if (isGroup) {
        editGroup(index);
      } else {
        editRule(index);
      }
    }

    Widget row(int pos) {
      final i = indices?[pos] ?? pos;
      final raw = rows[i];
      final Json? p = raw is Json ? raw : null;
      final pieces = p == null ? raw.toString().split(',') : const <String>[];
      final simple =
          p == null &&
          pieces.length >= 2 &&
          (_ruleTypes.containsKey(pieces.first));
      final String title = p != null
          ? _nodeDisplayName(p['name'])
          : simple
          ? pieces.first == 'MATCH'
                ? '其余所有流量'
                : pieces[1]
          : raw.toString();
      final info = p != null
          ? '${_miTypes[p['type']] ?? p['type']} · ${_strings(p['proxies']).length} 个成员 · ${_strings(p['use']).length} 个提供方${_autoGroup(p) ? ' · 自动收集' : ''}'
          : simple
          ? '${_ruleTypes[pieces.first]} → ${_nodeDisplayName(pieces[pieces.last == 'no-resolve' ? pieces.length - 2 : pieces.length - 1])}'
          : '高级规则';
      final failed = badTab == draft.tab && badRow == i;
      return Material(
        key: ValueKey('${draft.tab}-$i'),
        color: failed ? context.fl.dangerFill : context.fl.canvas,
        child: Column(
          children: [
            ListTile(
              onTap: () => edit(i),
              contentPadding: EdgeInsets.zero,
              horizontalTitleGap: 6,
              minLeadingWidth: 34,
              leading: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (filter.isEmpty)
                    ReorderableDragStartListener(
                      index: pos,
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Icon(
                          Icons.drag_indicator,
                          size: 19,
                          color: context.fl.muted,
                        ),
                      ),
                    ),
                  Text('${i + 1}', style: context.fl.compact),
                ],
              ),
              title: Text(
                title,
                style: TextStyle(
                  fontSize: 14,
                  color: failed ? context.fl.danger : context.fl.text,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                info,
                style: context.fl.compact,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: PopupMenuButton<String>(
                tooltip: '第 ${i + 1} 项操作',
                onSelected: (op) {
                  switch (op) {
                    case 'edit':
                      edit(i);
                    case 'first':
                      move(isGroup, i, 0);
                    case 'up':
                      move(isGroup, i, i - 1);
                    case 'down':
                      move(isGroup, i, i + 1);
                    case 'last':
                      move(isGroup, i, count - 1);
                    case 'delete':
                      remove(isGroup, i);
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'edit', child: Text('编辑')),
                  if (i > 0) ...[
                    const PopupMenuItem(value: 'first', child: Text('移至顶部')),
                    const PopupMenuItem(value: 'up', child: Text('上移一位')),
                  ],
                  if (i < count - 1) ...[
                    const PopupMenuItem(value: 'down', child: Text('下移一位')),
                    const PopupMenuItem(value: 'last', child: Text('移至底部')),
                  ],
                  PopupMenuItem(
                    value: 'delete',
                    child: Text(
                      '删除',
                      style: TextStyle(color: context.fl.danger),
                    ),
                  ),
                ],
              ),
            ),
            divider,
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        space,
        Row(
          children: [
            Expanded(
              child: Text(
                '${isGroup ? '策略组' : '分流规则'} · $count',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            FilledButton.icon(
              onPressed: () => isGroup ? editGroup() : editRule(),
              icon: const Icon(Icons.add, size: 18),
              label: Text(isGroup ? '新增策略组' : '新增规则'),
            ),
          ],
        ),
        space,
        Text(
          isGroup
              ? '把多个出口放进同一组，再让规则使用这个组。点选编辑，拖动左侧手柄排序。'
              : cfg['mode'] == 'rule'
              ? '从上到下匹配。可拖动排序，通常把“其余所有流量”放在最后。'
              : '当前分流模式会跳过规则。需要规则生效时，请在概览选择“规则”。',
          style: context.fl.compact,
        ),
        space,
        if (isGroup)
          Wrap(
            spacing: 6,
            children: [
              TextButton.icon(
                onPressed: openBoard,
                icon: const Icon(Icons.account_tree_outlined, size: 17),
                label: const Text('编排策略组'),
              ),
              TextButton.icon(
                onPressed: autoGroups,
                icon: const Icon(Icons.auto_awesome_motion_outlined, size: 17),
                label: const Text('自动分组'),
              ),
            ],
          )
        else
          Wrap(
            spacing: 4,
            children: [
              TextButton.icon(
                onPressed: conflict ? null : openRuleBoard,
                icon: const Icon(Icons.reorder),
                label: const Text('规则编排'),
              ),
              TextButton.icon(
                onPressed: manageSets,
                icon: const Icon(Icons.library_books_outlined, size: 17),
                label: const Text('规则集'),
              ),
              TextButton.icon(
                onPressed: openRuleMarket,
                icon: const Icon(Icons.storefront_outlined, size: 17),
                label: const Text('规则市场'),
              ),
              TextButton.icon(
                onPressed: reviewRules,
                icon: const Icon(Icons.checklist, size: 17),
                label: const Text('优先级检查'),
              ),
            ],
          ),
        if (count > 0) ...[
          filterBar(isGroup ? '搜索策略组、成员' : '搜索条件、应用或策略'),
          space,
        ],
        Expanded(
          child: (indices?.isEmpty ?? rows.isEmpty)
              ? empty(
                  isGroup ? Icons.hub_outlined : Icons.alt_route,
                  filter.isNotEmpty
                      ? '没有匹配项'
                      : isGroup
                      ? '创建第一个策略组'
                      : '还没有规则',
                  filter.isNotEmpty
                      ? '请更换搜索词。'
                      : isGroup
                      ? '选择手动或自动策略，再添加可用节点。'
                      : '新增规则来设置特定流量的出口。',
                )
              : ReorderableListView.builder(
                  scrollController: listScroll,
                  buildDefaultDragHandles: false,
                  itemCount: indices?.length ?? count,
                  onReorderItem: (a, b) {
                    if (filter.isEmpty && !busy) move(isGroup, a, b);
                  },
                  itemBuilder: (_, i) => row(i),
                ),
        ),
      ],
    );
  }

  Future<void> dnsServers(String key) async {
    var value = _strings(cfg['dns'][key]).join('\n');
    final result = await showDialog<List<String>>(
      context: context,
      builder: (context) {
        return AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(16),
          title: Text(_miDns[key]!),
          content: SizedBox(
            width: 460,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(switch (key) {
                  'default-nameserver' => '用于解析 DNS 服务器自身的域名。请填写 IP 地址，每行一个。',
                  'proxy-server-nameserver' => '只用于解析代理节点的域名。清空后沿用主解析设置。',
                  'fallback' => '按备用条件使用，每行一个服务器。条件可在 DNS 页单独设置。',
                  _ => '可用 IP、DoH 或 DoT 地址，每行一个。请使用可信的解析服务。',
                }, style: context.fl.compact),
                space,
                TextFormField(
                  initialValue: value,
                  style: mono,
                  minLines: 4,
                  maxLines: 9,
                  enableSuggestions: false,
                  autocorrect: false,
                  onChanged: (s) => value = s,
                  decoration: const InputDecoration(
                    hintText: '223.5.5.5\n119.29.29.29',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                context,
                value
                    .split('\n')
                    .map((v) => v.trim())
                    .where((v) => v.isNotEmpty)
                    .toList(),
              ),
              child: const Text('保存到草稿'),
            ),
          ],
        );
      },
    );
    if (!mounted || result == null) return;
    mutate(() => draft.updateDns({key: result}));
  }

  Widget dns() {
    final Json current = cfg['dns'];
    void edit(Json patch) => mutate(() => draft.updateDns(patch));
    return ListView(
      children: [
        Row(
          children: [
            Expanded(child: heading('解析方式')),
            TextButton.icon(
              onPressed: testDns,
              icon: const Icon(Icons.search, size: 17),
              label: const Text('DNS 测试'),
            ),
          ],
        ),
        box([
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('使用 Mihomo DNS'),
            value: current['enable'] == true,
            onChanged: (b) => edit({'enable': b}),
            subtitle: Text('关闭时使用系统解析，保留下方设置。', style: context.fl.compact),
          ),
          divider,
          space,
          Wrap(
            spacing: 9,
            runSpacing: 6,
            children: [
              for (final mode in ['redir-host', 'fake-ip', 'normal'])
                ChoiceChip(
                  label: Text(switch (mode) {
                    'redir-host' => '返回真实 IP',
                    'fake-ip' => '使用 Fake IP',
                    _ => '普通模式',
                  }),
                  selected: current['enhanced-mode'] == mode,
                  onSelected: (_) => edit({'enhanced-mode': mode}),
                ),
            ],
          ),
          space,
          Text(switch (current['enhanced-mode']) {
            'fake-ip' => '先返回虚拟 IP，由内核在连接时匹配域名。少数应用可能无法使用。',
            'normal' => '只进行 DNS 解析，不维护域名到 IP 的映射。',
            _ => '返回解析到的真实地址，并记录域名映射。',
          }, style: context.fl.compact),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('解析 IPv6 地址'),
            value: current['ipv6'] == true,
            onChanged: (v) => edit({'ipv6': v}),
          ),
        ]),
        heading('选择解析服务器'),
        box([
          Text('预设仅替换主解析和引导解析，并打开 Mihomo DNS。', style: context.fl.compact),
          space,
          Wrap(
            spacing: 8,
            runSpacing: 5,
            children: [
              for (final item in [
                ('普通 DNS', ['223.5.5.5', '119.29.29.29']),
                (
                  '加密 DNS',
                  ['https://doh.pub/dns-query', 'tls://223.5.5.5:853'],
                ),
              ])
                OutlinedButton(
                  onPressed: () => edit({
                    'enable': true,
                    'nameserver': item.$2,
                    'default-nameserver': ['223.5.5.5', '119.29.29.29'],
                  }),
                  child: Text(item.$1),
                ),
            ],
          ),
          space,
          for (final key in _miDns.keys) ...[
            divider,
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(_miDns[key]!),
              subtitle: Text(
                _strings(current[key]).isEmpty
                    ? '尚未指定'
                    : _strings(current[key]).join('\n'),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: mono.copyWith(color: context.fl.muted),
              ),
              trailing: const Icon(Icons.edit_outlined, size: 18),
              onTap: () => dnsServers(key),
            ),
          ],
        ]),
        dnsPolicyCard(current),
      ],
    );
  }

  Widget network() => ListView(
    children: [
      heading('分流模式'),
      modeCard(),
      heading('连接偏好'),
      box([
        for (final pair in [
          (
            'ipv6',
            Platform.isWindows
                ? '关闭后，TUN 只接管 IPv4。若 TUN 正在运行，路由变更将在下次开启时生效。'
                : '允许使用 IPv6 网络。请确认所在网络和代理节点支持 IPv6。',
          ),
          ('unified-delay', '统一不同协议的延迟测试口径，便于比较节点响应时间。'),
          ('tcp-concurrent', '目标有多个 IP 时并行建立连接，使用最先连接成功的地址。'),
        ]) ...[
          if (pair.$1 != 'ipv6') divider,
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(_miNames[pair.$1]!),
            subtitle: Text(pair.$2, style: context.fl.compact),
            value: cfg[pair.$1] == true,
            onChanged: (v) => mutate(() => draft.edit(pair.$1, v)),
          ),
        ],
      ]),
      Text(
        Platform.isWindows
            ? '在仪表盘分别开关系统代理和 TUN，可同时使用。在设置中管理端口与局域网访问。'
            : '在仪表盘开启 TUN，在设置中管理端口与局域网访问。',
        style: context.fl.compact,
      ),
      space,
      OutlinedButton.icon(
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => NetworkOptionsPage(gateway: widget.gateway),
          ),
        ),
        icon: const Icon(Icons.settings_ethernet),
        label: const Text('网络与 TUN 设置'),
      ),
    ],
  );
}

bool _autoGroup(Json p) =>
    p['include-all'] == true ||
    p['include-all-proxies'] == true ||
    p['include-all-providers'] == true;

class _GroupEditor extends StatefulWidget {
  const _GroupEditor({
    required this.original,
    required this.groups,
    required this.proxies,
    required this.providers,
  });
  final Json? original;
  final List<Json> groups, proxies, providers;
  @override
  State<_GroupEditor> createState() => _GroupEditorState();
}

class _GroupEditorState extends State<_GroupEditor> {
  Json get old => widget.original ?? const {};
  late String name = old['name'] ?? '';
  late String type = old['type'] ?? 'select';
  late String url = old['url'] ?? _defaultTestUrl;
  late String interval = '${old['interval'] ?? 300}',
      tolerance = '${old['tolerance'] ?? 50}';
  late String strategy = old['strategy'] ?? 'consistent-hashing';
  late bool lazy = old['lazy'] ?? true;
  late bool includeAll = _autoGroup(old);
  late String pattern = old['filter'] ?? '',
      excluded = old['exclude-filter'] ?? '';
  int filterRevision = 0;
  late List<String> members = _strings(old['proxies']).toList(),
      sources = _strings(old['use']).toList();
  String? error;

  Future<void> select(bool providers) async {
    final options = <String, String>{
      if (providers) ...{
        for (final p in widget.providers)
          if (p['kind'] == 'proxy') p['name']: '节点提供方',
      } else ...{
        'DIRECT': '直连',
        'REJECT': '拒绝',
        for (final g in widget.groups)
          if (g['name'] != old['name']) g['name']: '策略组',
        for (final n in widget.proxies) n['name']: n['type'],
      },
    };
    final result = await showDialog<List<String>>(
      context: context,
      builder: (_) => _MemberPicker(
        title: providers ? '选择节点提供方' : '选择组成员',
        options: options,
        initial: providers ? sources : members,
      ),
    );
    if (!mounted || result == null) return;
    setState(() {
      if (providers) {
        sources = result;
      } else {
        members = result;
      }
      error = null;
    });
  }

  void save() {
    final trimmed = name.trim();
    final auto = type != 'select';
    final changedType = old['type'] != type;
    String? validation() {
      if (trimmed.isEmpty || trimmed.contains(',')) return '请填写不含逗号的策略组名称。';
      if (trimmed != old['name'] &&
          (['DIRECT', 'REJECT', 'GLOBAL'].contains(trimmed) ||
              [
                ...widget.groups,
                ...widget.proxies,
              ].any((n) => n['name'] == trimmed))) {
        return '名称已被节点或其他策略使用，请换一个。';
      }
      if (members.isEmpty && sources.isEmpty && !includeAll) {
        return '请至少选择一个成员或节点提供方。';
      }
      if (_wouldCycle(widget.groups, old['name'] ?? trimmed, members)) {
        return '嵌套策略组不能互相引用，请调整成员。';
      }
      if (auto) {
        final endpoint = Uri.tryParse(url.trim());
        if (url != old['url'] &&
            (endpoint == null ||
                endpoint.host.isEmpty ||
                !['https', 'http'].contains(endpoint.scheme))) {
          return '请填写完整的 HTTP 或 HTTPS 测速地址。';
        }
        if ((int.tryParse(interval) ?? -1) < 0) return '检测间隔须为非负整数。';
        if (type == 'url-test' && (int.tryParse(tolerance) ?? -1) < 0) {
          return '延迟容差须为非负整数。';
        }
      }
      return null;
    }

    final message = validation();
    if (message != null) {
      setState(() => error = message);
      return;
    }
    final output = <String, dynamic>{
      ...old,
      'type': type,
      'name': trimmed,
      'proxies': members,
      'use': sources,
      if (includeAll != _autoGroup(old)) ...{
        'include-all': includeAll,
        'include-all-proxies': false,
        'include-all-providers': false,
      },
      if (pattern.trim() != (old['filter'] ?? '')) 'filter': pattern.trim(),
      if (excluded.trim() != (old['exclude-filter'] ?? ''))
        'exclude-filter': excluded.trim(),
    };
    if (changedType) {
      for (final k in ['url', 'interval', 'tolerance', 'strategy', 'lazy']) {
        output.remove(k);
      }
    }
    if (auto) {
      if (changedType || url != (old['url'] ?? _defaultTestUrl)) {
        output['url'] = url.trim();
      }
      if (changedType || interval != '${old['interval'] ?? 300}') {
        output['interval'] = int.parse(interval);
      }
      if (changedType || lazy != (old['lazy'] ?? true)) output['lazy'] = lazy;
      if (type == 'url-test' &&
          (changedType || tolerance != '${old['tolerance'] ?? 50}')) {
        output['tolerance'] = int.parse(tolerance);
      }
      if (type == 'load-balance' &&
          (changedType ||
              strategy != (old['strategy'] ?? 'consistent-hashing'))) {
        output['strategy'] = strategy;
      }
    }
    Navigator.pop(context, output);
  }

  Widget chosen(bool providers) {
    final names = providers ? sources : members;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('${providers ? '节点提供方' : '组成员'} · ${names.length}'),
            ),
            TextButton.icon(
              onPressed: () => select(providers),
              icon: const Icon(Icons.add, size: 17),
              label: Text(providers ? '选择来源' : '选择成员'),
            ),
          ],
        ),
        if (names.isNotEmpty)
          SizedBox(
            width: 540,
            height: (names.length * 48.0).clamp(48.0, 192.0),
            child: ReorderableListView.builder(
              primary: false,
              buildDefaultDragHandles: false,
              itemCount: names.length,
              onReorderItem: (a, b) =>
                  setState(() => names.insert(b, names.removeAt(a))),
              itemBuilder: (_, i) => Row(
                key: ValueKey(i),
                children: [
                  ReorderableDragStartListener(
                    index: i,
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: Icon(
                        Icons.drag_indicator,
                        size: 20,
                        color: context.fl.muted,
                      ),
                    ),
                  ),
                  gap,
                  Expanded(
                    child: Text(
                      _nodeDisplayName(names[i]),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: '移除 ${_nodeDisplayName(names[i])}',
                    onPressed: () => setState(() => names.removeAt(i)),
                    icon: const Icon(Icons.close, size: 17),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    insetPadding: const EdgeInsets.all(16),
    title: Text(widget.original == null ? '新增策略组' : '编辑策略组'),
    content: SizedBox(
      width: 570,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _input('策略组名称', _nodeDisplayName(name), (s) => name = s),
          space,
          Wrap(
            spacing: 7,
            runSpacing: 4,
            children: [
              for (final e in _miTypes.entries)
                ChoiceChip(
                  label: Text(e.value),
                  selected: e.key == type,
                  onSelected: (_) => setState(() {
                    type = e.key;
                    error = null;
                  }),
                ),
            ],
          ),
          space,
          Text(switch (type) {
            'select' => '在代理节点页手动选择一个可用出口。',
            'url-test' => '定期测速，按延迟和容差选择出口。',
            'fallback' => '依次选用可用成员。请把首选出口拖到最前。',
            'load-balance' => '在多个可用出口之间分配新连接。',
            _ => '保留配置中的 $type 策略。',
          }, style: context.fl.compact),
          space,
          divider,
          chosen(false),
          if (widget.providers.any((p) => p['kind'] == 'proxy') ||
              sources.isNotEmpty)
            chosen(true),
          Text('可选择其他策略组作为成员，组成多层策略。', style: context.fl.compact),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('自动收集节点'),
            subtitle: Text(
              _autoGroup(old) && old['include-all'] != true
                  ? '沿用来源的自动收集范围。'
                  : '收集全部节点和提供方，跟随订阅更新。',
              style: context.fl.compact,
            ),
            value: includeAll,
            onChanged: (v) => setState(() => includeAll = v),
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('地区和正则筛选'),
            subtitle: Text(
              pattern.isEmpty && excluded.isEmpty
                  ? '按自动收集或提供方的节点名称过滤'
                  : '已设置筛选规则',
              style: context.fl.compact,
            ),
            children: [
              Text(
                '点地区会替换包含条件并启用自动收集。名称匹配仅供筛选，不能确认服务器实际位置。',
                style: context.fl.compact,
              ),
              Wrap(
                spacing: 6,
                children: [
                  for (final region in _regions.entries)
                    ActionChip(
                      label: Text(region.key),
                      onPressed: () => setState(() {
                        pattern = region.value;
                        includeAll = true;
                        filterRevision++;
                      }),
                    ),
                ],
              ),
              space,
              KeyedSubtree(
                key: ValueKey(filterRevision),
                child: _input('包含正则', pattern, (v) => pattern = v),
              ),
              space,
              _input('排除正则', excluded, (v) => excluded = v, hint: '维护|过期'),
              space,
            ],
          ),
          if (type != 'select') ...[
            space,
            _input('测速地址', url, (s) => url = s),
            space,
            _input('检测间隔（秒）', interval, (s) => interval = s, number: true),
            if (type == 'url-test') ...[
              space,
              _input('延迟容差（毫秒）', tolerance, (s) => tolerance = s, number: true),
            ],
            if (type == 'load-balance') ...[
              space,
              _dropdown('分配方式', strategy, {
                'consistent-hashing': '一致性哈希',
                'round-robin': '轮询',
                'sticky-sessions': '会话保持',
              }, (v) => setState(() => strategy = v)),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('按需检测'),
              subtitle: Text('仅在该组被使用时测速。', style: context.fl.compact),
              value: lazy,
              onChanged: (v) => setState(() => lazy = v),
            ),
          ],
          if (error != null)
            Text(
              error!,
              style: context.fl.compact.copyWith(color: context.fl.danger),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: save, child: const Text('保存到草稿')),
    ],
  );
}

Widget _input(
  String label,
  String initial,
  ValueChanged<String> write, {
  bool number = false,
  String? hint,
}) => TextFormField(
  key: ValueKey(label),
  initialValue: initial,
  keyboardType: number ? TextInputType.number : TextInputType.text,
  autocorrect: false,
  enableSuggestions: false,
  decoration: InputDecoration(labelText: label, hintText: hint),
  onChanged: write,
);

Widget _dropdown(
  String label,
  String selected,
  Map<String, String> options,
  ValueChanged<String> change,
) => DropdownButtonFormField<String>(
  initialValue: selected,
  isExpanded: true,
  decoration: InputDecoration(labelText: label),
  items: [
    for (final e in {
      ...options,
      if (!options.containsKey(selected)) selected: selected,
    }.entries)
      DropdownMenuItem(
        value: e.key,
        child: Text(e.value, overflow: TextOverflow.ellipsis),
      ),
  ],
  onChanged: (v) {
    if (v != null) change(v);
  },
);

class _MemberPicker extends StatefulWidget {
  const _MemberPicker({
    required this.title,
    required this.options,
    required this.initial,
    this.single = false,
  });
  final String title;
  final Map<String, String> options;
  final List<String> initial;
  final bool single;
  @override
  State<_MemberPicker> createState() => _MemberPickerState();
}

class _MemberPickerState extends State<_MemberPicker> {
  late final selectedNames = widget.initial.toSet();
  String filter = '';
  @override
  Widget build(BuildContext context) {
    final visible = widget.options.entries
        .where((e) => '${e.key} ${e.value}'.toLowerCase().contains(filter))
        .toList();
    return AlertDialog(
      insetPadding: const EdgeInsets.all(12),
      scrollable: true,
      title: Text(widget.title),
      content: SizedBox(
        width: 490,
        height: MediaQuery.sizeOf(context).height * .55,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(
                hintText: '搜索名称或类型',
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: (s) => setState(() => filter = s.trim().toLowerCase()),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: visible.length,
                itemBuilder: (c, i) {
                  final item = visible[i];
                  final on = selectedNames.contains(item.key);
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(_nodeDisplayName(item.key)),
                    subtitle: Text(item.value, style: context.fl.compact),
                    trailing: Icon(
                      widget.single
                          ? (on
                                ? Icons.radio_button_checked
                                : Icons.radio_button_off)
                          : (on
                                ? Icons.check_box
                                : Icons.check_box_outline_blank),
                      color: on ? context.fl.primary : context.fl.muted,
                    ),
                    onTap: () {
                      if (widget.single) {
                        Navigator.pop(context, [item.key]);
                        return;
                      }
                      setState(() {
                        if (on) {
                          selectedNames.remove(item.key);
                        } else {
                          selectedNames.add(item.key);
                        }
                      });
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        if (!widget.single)
          FilledButton(
            onPressed: () => Navigator.pop(context, selectedNames.toList()),
            child: Text('确定 · ${selectedNames.length}'),
          ),
      ],
    );
  }
}

const _ruleTypes = {
  'DOMAIN-SUFFIX': '域名及其子域名',
  'DOMAIN': '完整域名',
  'DOMAIN-KEYWORD': '域名关键词',
  'IP-CIDR': '目标 IPv4 网段',
  'IP-CIDR6': '目标 IPv6 网段',
  'SRC-IP-CIDR': '来源网段',
  'DST-PORT': '目标端口',
  'PROCESS-NAME': '进程名称或应用包名',
  'PROCESS-PATH': '进程路径',
  'NETWORK': '传输协议',
  'GEOIP': 'IP 所属地区',
  'GEOSITE': '内置域名分类',
  'RULE-SET': '订阅规则集',
  'MATCH': '其余所有流量',
};

class _RuleEditor extends StatefulWidget {
  const _RuleEditor({
    required this.original,
    required this.targets,
    required this.sets,
  });
  final String? original;
  final List<String> targets, sets;
  @override
  State<_RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<_RuleEditor> {
  String type = 'DOMAIN-SUFFIX', value = '', target = 'DIRECT';
  bool noResolve = false;
  String? error;
  bool get canSkip =>
      ['IP-CIDR', 'IP-CIDR6', 'GEOIP', 'RULE-SET'].contains(type);
  @override
  void initState() {
    super.initState();
    final original = widget.original;
    if (original == null) return;
    final fields = original.split(',').map((s) => s.trim()).toList();
    if (fields.last == 'no-resolve') {
      noResolve = true;
      fields.removeLast();
    }
    if (fields.isEmpty ||
        !_ruleTypes.containsKey(fields.first) ||
        fields.length != (fields.first == 'MATCH' ? 2 : 3)) {
      type = 'advanced';
      value = original;
    } else {
      type = fields.first;
      target = fields.last;
      if (type != 'MATCH') value = fields[1];
    }
  }

  Future<void> choose() async {
    final result = await showDialog<List<String>>(
      context: context,
      builder: (_) => _MemberPicker(
        title: '选择出口',
        options: {
          for (final s in widget.targets)
            s: s == 'DIRECT'
                ? '直连'
                : s == 'REJECT'
                ? '拒绝连接'
                : '策略组或节点',
        },
        initial: [target],
        single: true,
      ),
    );
    if (mounted && result != null) setState(() => target = result.single);
  }

  void save() {
    final content = value.trim();
    if (type != 'MATCH' &&
        (content.isEmpty || type != 'advanced' && content.contains(','))) {
      setState(() => error = '请填写有效的匹配条件。');
      return;
    }
    Navigator.pop(
      context,
      type == 'advanced'
          ? content
          : [
              type,
              if (type != 'MATCH') content,
              target,
              if (canSkip && noResolve) 'no-resolve',
            ].join(','),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hint = switch (type) {
      'DOMAIN-SUFFIX' => 'example.com',
      'DOMAIN' => 'api.example.com',
      'DOMAIN-KEYWORD' => 'example',
      'IP-CIDR' || 'SRC-IP-CIDR' => '192.168.0.0/16',
      'IP-CIDR6' => '2001:db8::/32',
      'DST-PORT' => '443',
      'PROCESS-NAME' => 'app.exe',
      'GEOIP' => 'CN',
      'NETWORK' => 'TCP 或 UDP',
      _ => null,
    };
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.all(16),
      title: Text(widget.original == null ? '新增规则' : '编辑规则'),
      content: SizedBox(
        width: 500,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _dropdown(
              '匹配方式',
              type,
              {..._ruleTypes, 'advanced': '高级 · 单条规则'},
              (v) => setState(() {
                if (v != type) {
                  type = v;
                  value = '';
                  noResolve = false;
                  error = null;
                }
              }),
            ),
            space,
            if (type == 'RULE-SET' && widget.sets.isNotEmpty)
              _dropdown('规则集', value, {
                for (final s in widget.sets) s: s,
              }, (v) => setState(() => value = v))
            else if (type != 'MATCH')
              _input(
                type == 'advanced' ? '完整规则' : _ruleTypes[type]!,
                value,
                (s) => value = s,
                hint: hint,
              )
            else
              Text('匹配所有尚未命中其他规则的流量。通常放在规则列表最后。', style: context.fl.compact),
            if (type != 'advanced')
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('使用出口'),
                subtitle: Text(
                  _nodeDisplayName(target),
                  style: mono.copyWith(color: context.fl.primary),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: choose,
              ),
            if (canSkip)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('跳过域名解析'),
                subtitle: Text('仅匹配已知的 IP 地址。', style: context.fl.compact),
                value: noResolve,
                onChanged: (b) => setState(() => noResolve = b),
              ),
            if (error != null)
              Text(
                error!,
                style: context.fl.compact.copyWith(color: context.fl.danger),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: save, child: const Text('保存到草稿')),
      ],
    );
  }
}
