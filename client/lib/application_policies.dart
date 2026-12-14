part of 'main.dart';

const _appPolicies = 'app-policies';
String _appTarget(String name) => switch (name) {
  '' => '跟随规则',
  'DIRECT' => '直连',
  'REJECT' => '拒绝',
  _ => _nodeDisplayName(name),
};

extension _ApplicationRules on _MihomoState {
  List<Json> get appRows => _maps(cfg[_appPolicies]);
  void replaceApps(List<Json> rows) =>
      mutate(() => draft.edit(_appPolicies, rows));

  Future<void> editApplication([int? index]) async {
    final current = index == null ? null : appRows[index];
    final result = await showDialog<List<Json>>(
      context: context,
      builder: (_) => _ApplicationEditor(
        api: widget.gateway,
        original: current,
        targets: [
          '',
          'DIRECT',
          'REJECT',
          for (final entry in groups) entry['name'],
        ],
        existing: {
          for (final app in appRows)
            if (app != current) (app['process'] as String).toLowerCase(),
        },
      ),
    );
    if (result == null || !mounted) return;
    final rows = appRows.toList();
    if (index != null) rows.removeAt(index);
    rows.insertAll(index ?? 0, result);
    replaceApps(rows);
  }

  Widget applicationPage() {
    final rows = appRows;
    final selected = rows.where((r) => r['capture'] == true).length;
    final groupNames = {for (final g in groups) g['name']};
    return ListView.builder(
      key: const PageStorageKey('application-rules'),
      itemCount: rows.length + 1,
      itemBuilder: (c, i) {
        if (i == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              space,
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: editApplication,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('添加应用'),
                  ),
                  Text(
                    '已配置 ${rows.length} 个应用  ·  抓包名单 $selected 个',
                    style: context.fl.compact,
                  ),
                ],
              ),
              space,
              Text(
                '应用出口优先于普通规则。抓包名单单独保存，应用修改后，在抓包窗口选择「按应用名单抓包」才会开始。',
                style: context.fl.compact,
              ),
              if (cfg['mode'] != 'rule')
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '当前模式跳过应用分流',
                    style: TextStyle(color: context.fl.warning, fontSize: 14),
                  ),
                  trailing: TextButton(
                    onPressed: () => mutate(() => draft.edit('mode', 'rule')),
                    child: const Text('改为规则模式'),
                  ),
                ),
              space,
              if (rows.isEmpty)
                box([
                  Icon(Icons.apps_rounded, color: context.fl.primary, size: 32),
                  space,
                  const Text('给不同应用选择不同出口'),
                  space,
                  Text(
                    Gateway.harmony
                        ? '应用归属需要 VPN 和系统支持。仅返回 UID 时只能确认当前连接的编号，重装后可能变化。未知连接不会匹配包名。'
                        : Gateway.mobileHost
                        ? '输入应用包名或选择出现过的应用。识别应用需要 VPN，系统未返回可靠身份时显示为未知。'
                        : '从运行进程选择，或填写完整进程名。同名进程共用一条配置。',
                    style: context.fl.compact,
                  ),
                ]),
            ],
          );
        }
        final row = rows[i - 1];
        final String target = row['target'];
        final missing =
            target != '' &&
            target != 'DIRECT' &&
            target != 'REJECT' &&
            !groupNames.contains(target);
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Material(
            color: context.fl.surface,
            borderRadius: BorderRadius.circular(12),
            child: ListTile(
              contentPadding: const EdgeInsets.only(left: 14, right: 4),
              title: Text(
                row['process'],
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
              subtitle: Text(
                [
                  missing ? '出口已失效，请重新选择' : _appTarget(target),
                  if (row['capture'] == true) '已加入抓包名单',
                ].join('  ·  '),
                style: context.fl.compact.copyWith(
                  color: missing ? context.fl.danger : context.fl.primary,
                ),
              ),
              onTap: () => editApplication(i - 1),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: '编辑应用',
                    onPressed: () => editApplication(i - 1),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                  ),
                  IconButton(
                    tooltip: '移除应用',
                    onPressed: () async {
                      if (await widget.confirm(
                            '移除应用配置？',
                            '${row['process']} 将恢复为普通规则，并从本配置的抓包名单移除。预检并应用后生效。',
                            '从草稿移除',
                          ) &&
                          mounted) {
                        replaceApps(rows.toList()..removeAt(i - 1));
                      }
                    },
                    icon: const Icon(Icons.delete_outline, size: 18),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ApplicationEditor extends StatefulWidget {
  const _ApplicationEditor({
    required this.api,
    required this.original,
    required this.existing,
    required this.targets,
  });
  final Gateway api;
  final Json? original;
  final Set<String> existing;
  final List<String> targets;
  @override
  State<_ApplicationEditor> createState() => _ApplicationEditorState();
}

class _ApplicationEditorState extends State<_ApplicationEditor> {
  late String target = widget.original?['target'] ?? 'DIRECT';
  late bool capture = widget.original?['capture'] == true;
  late String manual = widget.original?['process'] ?? '';
  final selected = <String>{};
  final choices = <String, String>{};
  String query = '', error = '', hint = '';
  bool loading = false;
  bool get editing => widget.original != null;
  @override
  void initState() {
    super.initState();
    if (!editing) unawaited(load());
  }

  Future<void> load() async {
    if (widget.api.remote || loading) return;
    setState(() {
      loading = true;
      hint = '';
    });
    final names = <String>{};
    if (Gateway.desktop) {
      try {
        final result = await widget.api.post('/flowlens/workspace', {
          'action': 'processes',
        });
        names.addAll(_strings(result));
      } catch (_) {
        hint = '无法读取运行进程，可手动填写。';
      }
    }
    try {
      final report = await widget.api.read('/flowlens/network-health?apps=1');
      for (final app in _maps(report['apps'])) {
        final name = app['app'] as String? ?? '';
        if (!['其他应用', '未知应用', '未识别', '未知进程'].contains(name)) names.add(name);
      }
    } catch (_) {
      if (!Gateway.desktop) hint = '无法读取最近应用，可手动填写包名。';
    }
    if (!mounted) return;
    choices.clear();
    for (final n
        in names.toList()
          ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()))) {
      final key = n.trim().toLowerCase();
      if (key.isEmpty ||
          key.startsWith('uid ') ||
          widget.existing.contains(key) ||
          key.contains(RegExp(r'[,，:/\\*?\r\n]'))) {
        continue;
      }
      choices[key] = n.trim();
    }
    setState(() => loading = false);
  }

  void save() {
    final names = <String, String>{};
    for (final name in [...selected, ...manual.split(RegExp(r'[,，;\n；]'))]) {
      final value = name.trim();
      if (value.isEmpty) continue;
      final key = value.toLowerCase();
      if (widget.existing.contains(key)) {
        setState(() => error = '此应用已有配置，请直接编辑原记录。');
        return;
      }
      if (key.startsWith('uid ') || value.contains(RegExp(r'[:/\\*?\r\n]'))) {
        setState(() => error = '请填写进程名或包名，不含路径、通配符或 UID。');
        return;
      }
      names.putIfAbsent(key, () => value);
    }
    if (names.isEmpty || (editing && names.length != 1)) {
      setState(() => error = editing ? '请填写一个进程名或包名。' : '请选择应用或手动填写名称。');
      return;
    }
    if (names.length + widget.existing.length > 512) {
      setState(() => error = '每份配置最多支持 512 个应用。');
      return;
    }
    if (!widget.targets.contains(target)) {
      setState(() => error = '原策略组已失效，请重新选择。');
      return;
    }
    if (target.isEmpty && !capture) {
      setState(() => error = '跟随普通规则时请勾选抓包名单，或移除此应用。');
      return;
    }
    Navigator.pop(context, <Json>[
      for (final name in names.values)
        {'process': name, 'target': target, 'capture': capture},
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final shown = choices.entries
        .where((e) => e.key.contains(query))
        .map((e) => e.value)
        .toList();
    return AlertDialog(
      insetPadding: const EdgeInsets.all(14),
      scrollable: true,
      title: Text(editing ? '编辑应用' : '添加应用'),
      content: SizedBox(
        width: 530,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextFormField(
              initialValue: manual,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: Gateway.mobileHost ? '应用包名' : '进程名或包名',
                hintText: Gateway.mobileHost
                    ? 'com.example.demo'
                    : Platform.isLinux
                    ? 'firefox'
                    : 'demo.exe',
                helperText: editing ? null : '可直接输入多个名称，用逗号分隔',
              ),
              onChanged: (v) => manual = v,
            ),
            if (!editing) ...[
              space,
              TextField(
                onChanged: (s) =>
                    setState(() => query = s.trim().toLowerCase()),
                decoration: InputDecoration(
                  isDense: true,
                  labelText: Gateway.desktop ? '搜索进程或最近应用' : '搜索最近应用',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: IconButton(
                    tooltip: '刷新应用',
                    onPressed: loading ? null : load,
                    icon: const Icon(Icons.refresh),
                  ),
                ),
              ),
              if (loading) const LinearProgressIndicator(),
              if (hint.isNotEmpty) Text(hint, style: context.fl.compact),
              if (shown.isNotEmpty)
                SizedBox(
                  height: 155,
                  child: ListView.builder(
                    itemCount: shown.length,
                    itemBuilder: (_, i) {
                      final n = shown[i];
                      return CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(
                          n,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        value: selected.contains(n),
                        onChanged: (v) => setState(() {
                          if (v == true) {
                            selected.add(n);
                          } else {
                            selected.remove(n);
                          }
                        }),
                      );
                    },
                  ),
                )
              else if (!loading)
                Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text('没有匹配的应用，可手动输入。', style: context.fl.compact),
                ),
              if (selected.isNotEmpty)
                Text('已选择 ${selected.length} 个应用', style: context.fl.compact),
            ],
            space,
            DropdownButtonFormField<String>(
              initialValue: widget.targets.contains(target) ? target : null,
              isExpanded: true,
              decoration: const InputDecoration(labelText: '分流出口'),
              items: [
                for (final name in widget.targets)
                  DropdownMenuItem(
                    value: name,
                    child: Text(
                      _appTarget(name),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (v) => setState(() => target = v ?? ''),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('加入抓包名单'),
              subtitle: Text(
                '只保存名单，不会开启抓包或 HTTPS 解密。',
                style: context.fl.compact,
              ),
              value: capture,
              onChanged: (v) => setState(() => capture = v == true),
            ),
            if (error.isNotEmpty)
              Text(error, style: TextStyle(color: context.fl.danger)),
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
