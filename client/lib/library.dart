part of 'main.dart';

/// Profile names and history metadata only. The library API never returns YAML,
/// URLs or saved credentials, including when viewing a snapshot.
class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key, required this.gateway, this.hasDraft = false});
  final Gateway gateway;
  final bool hasDraft;
  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  Json data = {};
  bool busy = false;
  String issue = '';
  List<Json> get entries => (data['entries'] as List? ?? []).cast<Json>();
  bool active(Json item) => data['active'] == item['id'];
  @override
  void initState() {
    super.initState();
    load();
  }

  String time(dynamic value) {
    if (value is! int || value <= 0 || value > 253402300799000) return '尚未更新';
    final d = DateTime.fromMillisecondsSinceEpoch(value);
    String two(int i) => i.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}  ${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
  }

  Future<Json?> load([Json? command]) async {
    if (busy || !mounted) return null;
    setState(() {
      busy = true;
      issue = '';
    });
    try {
      final Json value = await widget.gateway.read(
        '/flowlens/library',
        method: command == null ? 'GET' : 'POST',
        body: command == null
            ? null
            : {...command, 'revision': data['revision']},
      );
      if (!mounted) return null;
      if (value['entries'] != null) {
        setState(() => data = value);
        if (value['applied'] == true) {
          Navigator.pop(context, true);
        } else if (command != null) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                content: Text(
                  command['action'] == 'refresh' ? '订阅已更新' : '配置库已保存',
                ),
                duration: const Duration(seconds: 2),
              ),
            );
        }
      }
      return value;
    } catch (error) {
      if (mounted) {
        setState(
          () => issue = error.toString().replaceFirst('Exception: ', ''),
        );
      }
      return null;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> importFile() async {
    if (busy || widget.gateway.remote) return;
    final changed = await _importProfileFile(
      context,
      widget.gateway,
      hasDraft: widget.hasDraft,
      onSaved: (result) {
        if (mounted) {
          setState(() {
            data = result;
            issue = '';
          });
        }
      },
    );
    if (mounted && changed) Navigator.pop(context, true);
  }

  Future<bool> confirm(
    String title,
    String content,
    String primary, {
    bool danger = false,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: Text(content),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            FilledButton(
              style: danger
                  ? FilledButton.styleFrom(backgroundColor: context.fl.danger)
                  : null,
              onPressed: () => Navigator.pop(c, true),
              child: Text(primary),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> edit({
    Json? item,
    bool merge = false,
    bool clone = false,
  }) async {
    var sceneKey = 0;
    final create = item == null;
    String name = create
        ? ''
        : merge
        ? '${item['name']} · 合并'
        : clone
        ? '${item['name']} · 副本'
        : item['name'];
    var source = '', url = '';
    var automatic = false, subscription = false;
    final others = entries.where((e) => e['id'] != item?['id']).toList();
    String? other = others.firstOrNull?['id'];
    String error = '';
    final result = await showDialog<Json>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, update) {
          void submit() {
            if (name.trim().isEmpty) {
              update(() => error = '请填写配置名');
              return;
            }
            if (create && (subscription ? url : source).trim().isEmpty) {
              update(
                () => error = subscription
                    ? '请输入 HTTPS 订阅地址'
                    : '请粘贴完整的 Clash YAML',
              );
              return;
            }
            Navigator.pop(c, <String, dynamic>{
              'action': create
                  ? 'create'
                  : merge
                  ? 'merge'
                  : clone
                  ? 'clone'
                  : 'rename',
              'name': name.trim(),
              if (!create) 'id': item['id'],
              if (merge) 'other': other,
              if (create && !subscription) 'yaml': source,
              if (create && subscription) ...{
                'url': url.trim(),
                'auto': automatic,
              },
            });
          }

          return AlertDialog(
            insetPadding: const EdgeInsets.all(18),
            title: Text(
              create
                  ? '新增配置'
                  : merge
                  ? '合并为新配置'
                  : clone
                  ? '复制为新场景'
                  : '重命名',
            ),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (clone) ...[
                      Text(
                        '复制当前配置和本地修改。新场景独立保存，默认关闭自动更新，不影响当前连接。',
                        style: context.fl.compact,
                      ),
                      space,
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final option in ['家庭', '办公', '开发调试', '出差'])
                            ActionChip(
                              label: Text(option),
                              onPressed: () => update(() {
                                name = option;
                                sceneKey++;
                              }),
                            ),
                        ],
                      ),
                      space,
                    ],
                    TextFormField(
                      key: ValueKey(sceneKey),
                      initialValue: name,
                      onChanged: (s) => name = s,
                      maxLength: 64,
                      decoration: const InputDecoration(labelText: '配置名'),
                    ),
                    if (create) ...[
                      Wrap(
                        spacing: 8,
                        children: [
                          ChoiceChip(
                            label: const Text('本地 YAML'),
                            selected: !subscription,
                            onSelected: (_) =>
                                update(() => subscription = false),
                          ),
                          ChoiceChip(
                            label: const Text('订阅地址'),
                            selected: subscription,
                            onSelected: (_) =>
                                update(() => subscription = true),
                          ),
                        ],
                      ),
                      space,
                      if (subscription) ...[
                        TextFormField(
                          key: const ValueKey('subscription'),
                          initialValue: url,
                          onChanged: (s) => url = s,
                          obscureText: true,
                          autocorrect: false,
                          enableSuggestions: false,
                          decoration: const InputDecoration(
                            labelText: 'HTTPS 订阅地址',
                          ),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('每 6 小时自动更新'),
                          value: automatic,
                          onChanged: (v) => update(() => automatic = v),
                        ),
                      ] else
                        TextFormField(
                          key: const ValueKey('yaml'),
                          initialValue: source,
                          onChanged: (s) => source = s,
                          minLines: 7,
                          maxLines: 13,
                          autocorrect: false,
                          enableSuggestions: false,
                          style: mono,
                          decoration: const InputDecoration(
                            labelText: 'Clash YAML',
                            alignLabelWithHint: true,
                            hintText: '粘贴完整配置',
                          ),
                        ),
                      space,
                      Text(
                        '只添加可信来源。校验通过后保存，当前使用的配置保持不变。',
                        style: context.fl.compact,
                      ),
                    ],
                    if (merge) ...[
                      Text(
                        '主配置 · ${item!['name']}',
                        style: TextStyle(color: context.fl.primary),
                      ),
                      space,
                      DropdownButtonFormField<String>(
                        initialValue: other,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: '追加来源'),
                        items: [
                          for (final e in others)
                            DropdownMenuItem<String>(
                              value: e['id'],
                              child: Text(
                                e['name'],
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (v) => update(() => other = v),
                      ),
                      space,
                      const Text(
                        '保留主配置的策略组、规则和 DNS，追加另一份的节点与节点提供方。重名且相同的条目会去重，内容冲突时取消合并。',
                      ),
                      space,
                      Text(
                        '两份来源仍独立更新。副本可用「重新汇入」获取最新内容。选择全部节点的策略组会自动包含新节点。',
                        style: context.fl.compact,
                      ),
                    ],
                    if (error.isNotEmpty)
                      Text(error, style: TextStyle(color: context.fl.danger)),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: submit,
                child: Text(
                  create
                      ? '校验并保存'
                      : merge
                      ? '合并并保存'
                      : '保存',
                ),
              ),
            ],
          );
        },
      ),
    );
    if (result != null && mounted) await load(result);
  }

  Future<void> history(Json item) async {
    final value = await load({'action': 'history', 'id': item['id']});
    if (!mounted || value == null) return;
    final versions = (value['versions'] as List).cast<Json>();
    final selected = await showDialog<Json>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('版本历史 · ${item['name']}'),
        insetPadding: const EdgeInsets.all(18),
        content: SizedBox(
          width: 540,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '自动保留最近 10 次修改前的配置。选择版本，比较差异后可回滚。',
                  style: context.fl.compact,
                ),
                space,
                if (versions.isEmpty) const Text('还没有历史版本。'),
                for (final v in versions)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${v['reason']}前'),
                    subtitle: Text(time(v['at']), style: context.fl.compact),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.pop(c, v),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          if (versions.isNotEmpty)
            TextButton(
              onPressed: () =>
                  Navigator.pop(c, <String, dynamic>{'clear': true}),
              child: Text('清空历史', style: TextStyle(color: context.fl.danger)),
            ),
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    if (selected == null || !mounted) return;
    if (selected['clear'] == true) {
      if (await confirm(
        '清空版本历史？',
        '将删除「${item['name']}」的全部历史版本，保留当前内容。此操作无法撤销。',
        '清空',
        danger: true,
      )) {
        await load({'action': 'clear-history', 'id': item['id']});
      }
      return;
    }
    final target = {'id': item['id'], 'snapshot': selected['id']};
    final diff = await load({'action': 'diff', ...target});
    if (!mounted || diff == null) return;
    final rows = (diff['rows'] as List).cast<Json>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('版本差异'),
        insetPadding: const EdgeInsets.all(18),
        content: SizedBox(
          width: 600,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${item['name']}  ·  ${time(selected['at'])}',
                  style: context.fl.compact,
                ),
                space,
                if (rows.isEmpty) const Text('内容一致，无需回滚。'),
                for (final row in rows) ...[
                  divider,
                  space,
                  Text(
                    row['field'],
                    style: TextStyle(
                      color: context.fl.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text('当前　${row['current']}'),
                  Text(
                    '历史　${row['previous']}',
                    style: TextStyle(color: context.fl.muted),
                  ),
                  space,
                ],
                if (rows.isNotEmpty)
                  Text(
                    active(item)
                        ? '回滚会先保存当前版本，校验后立即重新应用。'
                        : '回滚会先保存当前版本，不影响使用中的配置。',
                    style: context.fl.compact,
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          if (rows.isNotEmpty)
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('回滚至此版本'),
            ),
        ],
      ),
    );
    if (ok == true) await load({'action': 'rollback', ...target});
  }

  Future<void> action(Json item, String action) async {
    final name = item['name'];
    switch (action) {
      case 'clone':
        await edit(item: item, clone: true);
        return;
      case 'rename':
        await edit(item: item);
        return;
      case 'merge':
        await edit(item: item, merge: true);
        return;
      case 'history':
        await history(item);
        return;
      case 'delete':
        if (!await confirm(
          '删除配置？',
          '将删除「$name」和它的所有历史版本。引用它的合并副本会保留现有内容，但无法再重新汇入。',
          '删除',
          danger: true,
        )) {
          return;
        }
      case 'switch':
        if (!await confirm(
          '切换到「$name」？',
          '校验后立即更换分流策略和 DNS。原配置会继续保留在配置库。',
          '切换并应用',
        )) {
          return;
        }
      case 'remerge':
        if (!await confirm(
          '重新汇入？',
          '用两份来源的最新内容重建「$name」，覆盖副本上的编辑。现有内容会先存为历史版本。${active(item) ? '完成后立即应用。' : ''}',
          '重新汇入',
        )) {
          return;
        }
    }
    await load({
      'action': action,
      'id': item['id'],
      if (action == 'auto') 'auto': item['auto'] != true,
    });
  }

  Widget card(Json item) {
    final current = active(item), sub = item['subscription'] == true;
    final sources = (item['sources'] as List? ?? []).cast<String>();
    final kind = sources.isNotEmpty
        ? '合并副本'
        : sub
        ? 'HTTPS 订阅'
        : '本地 YAML';
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: current ? context.fl.accentFill : context.fl.surface,
        border: Border.all(
          color: current ? context.fl.primary : context.fl.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                current
                    ? Icons.check_circle_outline
                    : sub
                    ? Icons.cloud_outlined
                    : Icons.description_outlined,
                color: current ? context.fl.primary : context.fl.muted,
              ),
              gap,
              Expanded(
                child: Text(
                  item['name'],
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (current)
                Text('使用中', style: TextStyle(color: context.fl.primary)),
              PopupMenuButton<String>(
                enabled: !busy,
                tooltip: '管理 ${item['name']}',
                onSelected: (v) => action(item, v),
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'clone', child: Text('复制为新场景')),
                  const PopupMenuItem(value: 'rename', child: Text('重命名')),
                  if (entries.length > 1)
                    const PopupMenuItem(value: 'merge', child: Text('合并为新配置')),
                  if (!current)
                    PopupMenuItem(
                      value: 'delete',
                      child: Text(
                        '删除配置',
                        style: TextStyle(color: context.fl.danger),
                      ),
                    ),
                ],
              ),
            ],
          ),
          Text('$kind  ·  ${time(item['updated'])}', style: context.fl.compact),
          if (sub && item['usage'] is Json)
            _SubscriptionUsage(data: item['usage']),
          if (sub && (item['notice'] ?? '') != '')
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                item['notice'],
                style: context.fl.compact.copyWith(color: context.fl.warning),
              ),
            ),
          if (sources.isNotEmpty)
            Text(sources.join('  +  '), style: context.fl.compact),
          if (sub)
            Row(
              children: [
                Switch(
                  value: item['auto'] == true,
                  onChanged: busy ? null : (_) => action(item, 'auto'),
                ),
                gap,
                Expanded(child: Text('每 6 小时自动更新', style: context.fl.compact)),
              ],
            ),
          if (sub && (item['lastSuccess'] ?? 0) > 0)
            Text(
              '上次更新成功  ·  ${time(item['lastSuccess'])}',
              style: context.fl.compact,
            ),
          if (sub && item['auto'] == true && (item['nextRefresh'] ?? 0) > 0)
            Text(
              '${item['retrying'] == true ? '第 ${item['failures']} 次重试' : '下次自动更新'}  ·  ${time(item['nextRefresh'])}',
              style: context.fl.compact.copyWith(
                color: item['retrying'] == true
                    ? context.fl.warning
                    : context.fl.muted,
              ),
            ),
          if ((item['problem'] ?? '') != '')
            Text(item['problem'], style: TextStyle(color: context.fl.danger)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (!current)
                FilledButton(
                  onPressed: busy ? null : () => action(item, 'switch'),
                  child: const Text('切换'),
                ),
              if (sub)
                TextButton.icon(
                  onPressed: busy ? null : () => action(item, 'refresh'),
                  icon: const Icon(Icons.sync, size: 17),
                  label: const Text('立即更新'),
                ),
              if (item['linked'] == true)
                TextButton.icon(
                  onPressed: busy ? null : () => action(item, 'remerge'),
                  icon: const Icon(Icons.merge, size: 17),
                  label: const Text('重新汇入'),
                ),
              TextButton.icon(
                onPressed: busy ? null : () => history(item),
                icon: const Icon(Icons.history, size: 17),
                label: Text('版本历史 (${item['history']})'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = entries.toList();
    final index = list.indexWhere(active);
    if (index > 0) list.insert(0, list.removeAt(index));
    return Scaffold(
      appBar: AppBar(
        title: const Text('配置库'),
        actions: [
          if (!widget.gateway.remote)
            TextButton.icon(
              onPressed: busy ? null : importFile,
              icon: const Icon(Icons.file_open_outlined, size: 18),
              label: const Text('导入文件'),
            ),
          IconButton(
            onPressed: busy ? null : () => load(),
            tooltip: '刷新列表',
            icon: const Icon(Icons.refresh),
          ),
          gap,
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (busy) const LinearProgressIndicator(minHeight: 2),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${list.length} 份配置',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      FilledButton.icon(
                        onPressed: busy || data['revision'] == null
                            ? null
                            : () => edit(),
                        icon: const Icon(Icons.add),
                        label: const Text('新增配置'),
                      ),
                    ],
                  ),
                ),
                if (issue.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Text(
                      issue,
                      style: TextStyle(color: context.fl.danger),
                    ),
                  ),
                Expanded(
                  child: ListView.builder(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 4,
                    ),
                    itemCount: list.length,
                    itemBuilder: (_, i) => card(list[i]),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
