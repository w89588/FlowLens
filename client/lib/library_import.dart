part of 'main.dart';

// Suggest a unique local display name without passing a device path to the core.
String _fileProfileName(String name, List<Json> entries) {
  final taken = entries.map((e) => e['name'].toString().toLowerCase()).toSet();
  final stem = name
      .split(RegExp(r'[/\\]'))
      .last
      .replaceFirst(RegExp(r'\.(yaml|yml|json)$', caseSensitive: false), '')
      .replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]'), '')
      .trim();
  final base =
      stem.isEmpty ||
          _nodeDisplayName(stem) != stem ||
          RegExp(r'[?@=]|[0-9A-Za-z_-]{32,}').hasMatch(stem)
      ? '导入配置'
      : stem;
  for (int i = 1; ; i++) {
    final suffix = i == 1 ? '' : ' ($i)';
    final candidate =
        String.fromCharCodes(base.runes.take(64 - suffix.length)).trimRight() +
        suffix;
    if (!taken.contains(candidate.toLowerCase())) return candidate;
  }
}

Future<bool> _importProfileFile(
  BuildContext context,
  Gateway gateway, {
  required bool hasDraft,
  ValueChanged<Json>? onSaved,
}) async {
  if (gateway.remote) return false;
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _ProfileImportDialog(
          gateway: gateway,
          hasDraft: hasDraft,
          onSaved: onSaved,
        ),
      ) ??
      false;
}

// Never echo parser output, local paths, provider URLs or platform messages.
String _profileFileError(Object error) {
  final msg = error is FormatException ? error.message : error.toString();
  if (msg.contains('8 MiB')) return '配置文件超过 8 MiB，请选择较小的文件。';
  if (msg.contains('依赖文件')) {
    return '本地节点或规则集文件缺失、不可用或过大。导入仅包含所选文件，请改用内联内容或 HTTPS 提供器。';
  }
  if (msg.contains('提供器加载失败')) return '提供器没有加载到有效节点或规则，请检查数据源。';
  if (msg.contains('试运行')) return '请先保留或回退正在试运行的配置。';
  if (msg.contains('UTF-8')) {
    return '请选择 UTF-8 编码的 YAML 或 JSON 文本文件，支持 UTF-8 BOM。';
  }
  if (msg.contains('文件为空')) return '所选配置文件为空，请重新选择。';
  if (msg.contains('文件发生变化')) return '读取时文件发生变化，请重新选择。';
  if (msg.contains('读取所选') || msg.contains('未返回可读取')) {
    return '无法读取所选文件，请检查文件是否可用。';
  }
  if (msg.contains('.yaml') || msg.contains('.yml')) {
    return '请选择 .yaml、.yml 或 .json 的 Mihomo 配置文件。';
  }
  if (msg.contains('JSON 格式')) return 'JSON 格式错误，请检查引号、逗号和括号。';
  final line = RegExp(r'YAML 第 ([0-9]{1,8}) 行').firstMatch(msg);
  if (line != null) return 'YAML 第 ${line[1]} 行附近格式错误，请检查缩进、引号和括号。';
  if (msg.contains('只支持一份')) return '一个文件只支持一份配置，请拆分后分别导入。';
  if (msg.contains('完整的 Mihomo') || msg.contains('缺少节点或规则')) {
    return '需要完整的 Mihomo 配置。请检查 proxies、proxy-providers 或 rules 字段。';
  }
  if (msg.contains('YAML 格式')) return '配置格式或字段类型错误，请检查缩进、重复字段和分流模式。';
  if (msg.contains('同名')) return '已有同名配置，请换一个名称。';
  if (msg.contains('配置名需要')) return '配置名需要 1 至 64 个可见字符。';
  if (msg.contains('配置库已变更')) return '配置库已变更，请关闭后刷新列表再试。';
  if (msg.contains('写入失败')) return '本机配置库写入失败，请检查磁盘空间和目录权限。';
  final where = RegExp(r'(rules|proxy-groups|proxies)\[([0-9]{1,8})\]')
      .firstMatch(msg);
  if (where != null) {
    final section = const {
      'rules': '规则',
      'proxy-groups': '策略组',
      'proxies': '节点',
    }[where[1]];
    return '第 ${int.parse(where[2]!) + 1} 项$section没有通过校验，请检查参数和引用。';
  }
  if (msg.contains('GeoIP') || msg.contains('GeoSite')) {
    return '请核对本机地理数据及配置中的地理分类。';
  }
  if (msg.contains('代理节点或代理组名称重复')) return '节点或策略组名称重复，请修改后重试。';
  if (msg.contains('循环引用')) return '策略组存在循环引用，请检查组成员。';
  if (msg.contains('dns.nameserver')) return '解析服务器配置错误，请检查 DNS 设置。';
  if (msg.contains('提供器')) return '请检查提供器的类型、来源和引用。';
  return '未能完成操作，请检查本机内核和配置文件后重试。';
}

class _ProfileImportDialog extends StatefulWidget {
  const _ProfileImportDialog({
    required this.gateway,
    required this.hasDraft,
    this.onSaved,
  });
  final Gateway gateway;
  final bool hasDraft;
  final ValueChanged<Json>? onSaved;
  @override
  State<_ProfileImportDialog> createState() => _ProfileImportDialogState();
}

class _ProfileImportDialogState extends State<_ProfileImportDialog> {
  final name = TextEditingController();
  ProfileDocument? file;
  Json? summary, saved;
  List<Json> entries = [];
  String revision = '', issue = '', progress = '请选择本机配置文件…';
  bool get busy => progress.isNotEmpty;
  bool get canApply =>
      saved != null &&
      !widget.hasDraft &&
      saved!['createdID'] is String &&
      saved!['createdID'] != '';
  @override
  void initState() {
    super.initState();
    unawaited(pick());
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<Json> post(Json body) async {
    if (widget.gateway.remote) throw StateError('本机操作');
    return await widget.gateway.post('/flowlens/library', {
      'revision': revision,
      ...body,
    });
  }

  Future<void> pick() async {
    setState(() {
      file = null;
      summary = null;
      issue = '';
      progress = '请选择本机配置文件…';
    });
    try {
      final selected = await widget.gateway.pickProfile();
      if (!mounted) return;
      if (selected == null) {
        Navigator.pop(context, false);
        return;
      }
      setState(() => progress = '正在本机检查文件结构…');
      final Json current = await widget.gateway.read('/flowlens/library');
      if (!mounted) return;
      revision = current['revision'];
      entries = _maps(current['entries']);
      final check = await post({
        'action': 'file-check',
        'yaml': selected.source,
        'format': selected.format,
      });
      if (!mounted) return;
      final proposed = _fileProfileName(selected.name, entries);
      name.value = TextEditingValue(
        text: proposed,
        selection: TextSelection.collapsed(offset: proposed.length),
      );
      setState(() {
        file = selected;
        summary = check;
      });
    } catch (e) {
      if (mounted) setState(() => issue = _profileFileError(e));
    } finally {
      if (mounted) setState(() => progress = '');
    }
  }

  Future<void> save() async {
    final selected = file;
    final chosen = name.text.trim();
    if (busy || selected == null || saved != null) return;
    if (chosen.isEmpty ||
        chosen.runes.length > 64 ||
        RegExp(r'[\x00-\x1f\x7f-\x9f]').hasMatch(chosen)) {
      setState(() => issue = '请输入 1 至 64 个可见字符。');
      return;
    }
    if (entries.any(
      (x) => x['name'].toString().toLowerCase() == chosen.toLowerCase(),
    )) {
      setState(() => issue = '已有同名配置，请换一个名称。');
      return;
    }
    if (_nodeDisplayName(chosen) != chosen) {
      setState(() => issue = '请勿在配置名称中放入认证信息或完整链接。');
      return;
    }
    setState(() {
      progress = '正在校验并加密保存…';
      issue = '';
    });
    try {
      final result = await post({
        'action': 'create',
        'name': chosen,
        'yaml': selected.source,
        'format': selected.format,
      });
      if (!mounted) return;
      setState(() {
        saved = result;
        revision = result['revision'];
        file = null;
      });
      widget.onSaved?.call(result);
    } catch (e) {
      if (mounted) setState(() => issue = _profileFileError(e));
    } finally {
      if (mounted) setState(() => progress = '');
    }
  }

  Future<void> apply() async {
    if (busy || !canApply) return;
    setState(() {
      progress = '正在切换配置…';
      issue = '';
    });
    try {
      final result = await post({
        'action': 'switch',
        'id': saved!['createdID'],
      });
      if (!mounted) return;
      if (result['active'] != saved!['createdID']) throw StateError('未切换');
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => issue = '新配置已保留在配置库中。${_profileFileError(e)}');
      }
    } finally {
      if (mounted) setState(() => progress = '');
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = summary;
    final done = saved != null;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.all(14),
        title: Text(done ? '已保存新配置' : '导入配置文件'),
        content: SizedBox(
          width: 500,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (busy) ...[
                Text(progress, style: context.fl.compact),
                space,
                const LinearProgressIndicator(minHeight: 2),
              ] else if (done) ...[
                Text('「${name.text.trim()}」已加密保存到配置库。当前使用的配置没有改变。'),
                space,
                Text(
                  widget.hasDraft
                      ? '未应用的草稿已保留。处理草稿后可在配置库切换。'
                      : canApply
                      ? '切换后将立即更新路由和 DNS，已有连接可能需要重建。'
                      : '可稍后在配置库中切换。',
                  style: context.fl.compact,
                ),
              ] else if (file != null && info != null) ...[
                Text(
                  '${file!.format.toUpperCase()}  ·  ${(file!.size / 1024).toStringAsFixed(1)} KiB  ·  ${_miModes[info['mode']] ?? 'Mihomo'}',
                  style: context.fl.compact,
                ),
                space,
                Text(
                  '${info['nodes']} 个节点  ·  ${info['groups']} 个策略组  ·  ${info['rules']} 条规则  ·  ${info['providers']} 个提供方',
                  style: TextStyle(color: context.fl.primary),
                ),
                space,
                TextField(
                  controller: name,
                  key: const ValueKey('profile-file-name'),
                  maxLength: 64,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(labelText: '新配置名称'),
                ),
                Text(
                  '通过内核校验后另存为本地配置，不覆盖已有配置，不自动切换。只导入可信来源的文件。',
                  style: context.fl.compact,
                ),
                if (widget.hasDraft) ...[
                  space,
                  Text('当前草稿将保留。', style: TextStyle(color: context.fl.primary)),
                ],
              ],
              if (issue.isNotEmpty) ...[
                space,
                Text(issue, style: TextStyle(color: context.fl.danger)),
              ],
            ],
          ),
        ),
        actions: busy
            ? null
            : [
                if (!done)
                  TextButton(onPressed: pick, child: const Text('重新选择')),
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(done ? (canApply ? '保留当前配置' : '完成') : '取消'),
                ),
                if (!done && file != null)
                  FilledButton(onPressed: save, child: const Text('校验并保存')),
                if (canApply)
                  FilledButton(onPressed: apply, child: const Text('切换并应用')),
              ],
      ),
    );
  }
}
