part of 'main.dart';

enum _QuickRoute {
  lan('仅局域网直连', '本机、局域网域名与私有地址保持直连。'),
  china('局域网和国内直连', '再按内置域名及 IP 数据识别国内流量。'),
  proxyDomain('仅代理指定域名', '匹配域名及其子域名，其他直连。'),
  proxyApp('仅代理指定应用', '匹配进程名或包名，其他直连。'),
  directDomain('指定域名直连', '局域网和所选域名直连，其他走策略组。'),
  directApp('指定应用直连', '局域网和所选应用直连，其他走策略组。'),
  development('开发调试', 'localhost、.test、.local、.lan 和私网地址直连，可追加测试站点。'),
  custom('自定义', '从现有草稿开始编辑完整规则，按你给出的顺序匹配。');

  const _QuickRoute(this.title, this.detail);
  final String title, detail;
  bool get usesList => this != lan && this != china && this != custom;
  bool get byApp => this == proxyApp || this == directApp;
  bool get onlySelected => this == proxyDomain || this == proxyApp;
  String get field => this == development
      ? '测试站点域名，每行一个（选填）'
      : byApp
      ? '进程名或 Android 包名，每行一个'
      : '域名后缀，每行一个';
  String get summary => this == custom
      ? '仅在规则引用时使用此组'
      : onlySelected
      ? '仅匹配的流量交给此组'
      : '其余流量交给此组';

  String? validate(String input) {
    if (this == custom) {
      final rows = _splitLines(input);
      if (rows.isEmpty) return '请至少填写一条分流规则。';
      for (var i = 0; i < rows.length; i++) {
        if (!rows[i].contains(',') && !rows[i].startsWith('⟪已隐藏-')) {
          return '第 ${i + 1} 条规则缺少匹配条件或目标。';
        }
      }
    }
    if (usesList) {
      final values = _splitLines(input);
      if (this != development && values.isEmpty) return '请至少填写一条匹配条件。';
      if (values.any(
        (s) =>
            s.contains(',') ||
            !byApp && (RegExp(r'[/\s:#?*@]').hasMatch(s) || s.startsWith('.')),
      )) {
        return '请填写有效条件，每行一个，域名不含协议、通配符或路径。';
      }
    }
    return null;
  }

  List<String> generate(String input, String group) {
    if (this == custom) return _splitLines(input);
    return <String>{
      'DOMAIN,localhost,DIRECT',
      'DOMAIN-SUFFIX,local,DIRECT',
      'DOMAIN-SUFFIX,lan,DIRECT',
      if (this == development) ...[
        'DOMAIN-SUFFIX,localhost,DIRECT',
        'DOMAIN-SUFFIX,test,DIRECT',
      ],
      'GEOIP,PRIVATE,DIRECT,no-resolve',
      if (this == china) ...['GEOSITE,cn,DIRECT', 'GEOIP,CN,DIRECT'],
      if (usesList)
        for (final v in _splitLines(input))
          '${byApp ? 'PROCESS-NAME' : 'DOMAIN-SUFFIX'},$v,${onlySelected ? group : 'DIRECT'}',
      'MATCH,${onlySelected ? 'DIRECT' : group}',
    }.toList();
  }
}

const _regions = {
  '香港': r'(?i)香港|港[区區]|Hong[ -]?Kong|(^|[^a-z])HK([^a-z]|$)|🇭🇰',
  '台湾': r'(?i)[台臺][湾灣北]|Taiwan|Taipei|(^|[^a-z])TW([^a-z]|$)|🇹🇼',
  '日本': r'(?i)日本|[东東]京|大阪|Japan|Tokyo|Osaka|(^|[^a-z])JP([^a-z]|$)|🇯🇵',
  '新加坡': r'(?i)新加坡|[狮獅]城|Singapore|(^|[^a-z])SG([^a-z]|$)|🇸🇬',
  '美国': r'(?i)美[国國]|United States|(^|[^a-z])USA?([^a-z]|$)|🇺🇸',
  '韩国': r'(?i)[韩韓][国國]|首[尔爾]|Korea|Seoul|(^|[^a-z])KR([^a-z]|$)|🇰🇷',
  '英国': r'(?i)英[国國]|[伦倫]敦|London|(^|[^a-z])(UK|GB)([^a-z]|$)|🇬🇧',
};

bool _wouldCycle(List<Json> groups, String name, List<String> members) {
  final graph = {for (final g in groups) g['name']: _strings(g['proxies'])};
  final queue = members.toList(), seen = <String>{};
  while (queue.isNotEmpty) {
    final next = queue.removeLast();
    if (next == name) return true;
    if (seen.add(next)) queue.addAll(graph[next] ?? const []);
  }
  return false;
}

List<String> _splitLines(String value) => const LineSplitter()
    .convert(value)
    .map((s) => s.trim())
    .where((s) => s.isNotEmpty)
    .toList();

Widget _multiInput(
  String label,
  String value,
  ValueChanged<String> onChanged, {
  String? hint,
}) => TextFormField(
  key: ValueKey(label),
  initialValue: value,
  autocorrect: false,
  enableSuggestions: false,
  minLines: 2,
  maxLines: 6,
  keyboardType: TextInputType.multiline,
  decoration: InputDecoration(
    labelText: label,
    hintText: hint,
    alignLabelWithHint: true,
  ),
  onChanged: onChanged,
);

// Skip opaque and complex forms. A partial overlap is not evidence that a
// rule can never match. Keep the user's original order until they edit it.
List<(int, String)> _priorityWarnings(List<String> lines) {
  final issues = <(int, String)>[];
  final keys = <String, int>{}, suffixes = <String, int>{};
  int? end;
  for (int i = 0; i < lines.length; i++) {
    if (end != null) {
      issues.add((i, '第 $end 条已匹配所有剩余流量'));
      continue;
    }
    final parts = lines[i].split(',').map((v) => v.trim()).toList();
    final type = parts.first.toUpperCase();
    if (type == 'MATCH' && parts.length == 2) {
      end = i + 1;
      continue;
    }
    if (!_ruleTypes.containsKey(type) || parts.length < 3 || parts.length > 4) {
      continue;
    }
    final domain = type == 'DOMAIN' || type == 'DOMAIN-SUFFIX';
    final value = domain ? parts[1].toLowerCase() : parts[1];
    final key = '$type,$value,${parts.length == 4 ? parts.last : ''}';
    int? before = keys[key];
    if (domain && parts.length == 3) {
      var suffix = value;
      while (suffix.isNotEmpty) {
        before ??= suffixes[suffix];
        final cut = suffix.indexOf('.');
        if (cut < 0) break;
        suffix = suffix.substring(cut + 1);
      }
      if (type == 'DOMAIN-SUFFIX') suffixes.putIfAbsent(value, () => i + 1);
    }
    if (before != null) issues.add((i, '条件已由第 $before 条覆盖'));
    keys.putIfAbsent(key, () => i + 1);
  }
  if (end == null) issues.add((-1, '未设置最终 MATCH，可添加兜底规则'));
  return issues;
}

extension _RoutingActions on _MihomoState {
  List<Json> get localSets => _maps(cfg['rule-providers']);

  Future<void> reviewRules() async {
    final items = _priorityWarnings(rules);
    final selected = await showDialog<int>(
      context: context,
      builder: (c) => AlertDialog(
        insetPadding: const EdgeInsets.all(14),
        scrollable: true,
        title: Text('优先级检查 · ${items.length}'),
        content: SizedBox(
          width: 510,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '检查条件重复、域名后缀覆盖和最终 MATCH 的位置。复杂逻辑、跳转和规则集内部需单独核对。',
                style: context.fl.compact,
              ),
              if (items.isEmpty) ...[
                space,
                Text('未发现常见顺序问题。', style: TextStyle(color: context.fl.primary)),
              ] else
                SizedBox(
                  height: 310,
                  child: ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (_, index) {
                      final (i, message) = items[index];
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(i < 0 ? '添加规则' : '第 ${i + 1} 条'),
                        subtitle: Text(message),
                        trailing: const Icon(Icons.edit_outlined),
                        onTap: () => Navigator.pop(c, i),
                      );
                    },
                  ),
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
    if (mounted && selected != null) {
      await editRule(selected < 0 ? null : selected);
    }
  }

  Future<void> manageSets() async {
    await showDialog<void>(
      context: context,
      builder: (outer) => StatefulBuilder(
        builder: (c, refresh) {
          final imported = _maps(cfg['providers'])
              .where((p) => p['kind'] == 'rule')
              .toList();
          final source = [...localSets, ...imported];
          Future<void> edit([Json? original]) async {
            final result = await showDialog<Json>(
              context: c,
              builder: (_) => _RuleSetEditor(
                original: original,
                names: {
                  for (final item in source)
                    if (!identical(original, item)) item['name'],
                },
              ),
            );
            if (result == null || !mounted || !c.mounted) return;
            final rows = localSets.toList();
            if (original == null) {
              rows.add(result);
            } else {
              rows[rows.indexOf(original)] = result;
            }
            mutate(() => draft.edit('rule-providers', rows));
            refresh(() {});
          }

          Future<void> removeSet(Json item) async {
            if (!await widget.confirm(
                  '移除本地规则集？',
                  '如规则或 DNS 策略仍引用「${item['name']}」，请同步调整。',
                  '移除',
                ) ||
                !mounted ||
                !c.mounted) {
              return;
            }
            mutate(
              () => draft.edit(
                'rule-providers',
                localSets.toList()..remove(item),
              ),
            );
            refresh(() {});
          }

          return AlertDialog(
            scrollable: true,
            insetPadding: const EdgeInsets.all(14),
            title: Text('规则集 · ${source.length}'),
            content: SizedBox(
              width: 510,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '新增后，在分流规则中选择“规则集”和目标策略。配置来源的规则集由订阅或 YAML 管理。',
                    style: context.fl.compact,
                  ),
                  if (source.isNotEmpty)
                    SizedBox(
                      height: 320,
                      child: ListView.builder(
                        itemCount: source.length,
                        itemBuilder: (_, i) {
                          final item = source[i];
                          final editable = i < localSets.length;
                          final lines = _strings(item['payload']);
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(item['name']),
                            subtitle: Text(
                              '${item['market'] != null
                                  ? '规则市场'
                                  : editable
                                  ? '本地'
                                  : '来源'} · ${item['behavior']} · ${item['type'] == 'inline' && editable ? '${lines.length} 条' : item['type']}',
                              style: context.fl.compact,
                            ),
                            trailing: editable
                                ? IconButton(
                                    tooltip: '移除规则集',
                                    icon: const Icon(Icons.delete_outline),
                                    onPressed: () => removeSet(item),
                                  )
                                : const Icon(Icons.lock_outline, size: 18),
                            onTap: editable ? () => edit(item) : null,
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('完成'),
              ),
              FilledButton(onPressed: () => edit(), child: const Text('新增规则集')),
            ],
          );
        },
      ),
    );
  }
}

class _RuleSetEditor extends StatefulWidget {
  const _RuleSetEditor({required this.original, required this.names});
  final Json? original;
  final Set<String> names;
  @override
  State<_RuleSetEditor> createState() => _RuleSetEditorState();
}

class _RuleSetEditorState extends State<_RuleSetEditor> {
  Json get old => widget.original ?? const {};
  late String name = old['name'] ?? '',
      origin = old['type'] ?? 'inline',
      behavior = old['behavior'] ?? 'domain';
  late String payload = _strings(old['payload']).join('\n'),
      format = old['format'] ?? 'yaml',
      interval = '${old['interval'] ?? 86400}';
  String? error;
  String address = '';
  void save() {
    final title = name.trim();
    final raw = address.trim().isEmpty ? old['url'] : address.trim();
    final seconds = int.tryParse(interval) ?? 0;
    String? validate() {
      if (title.isEmpty ||
          title.contains(',') ||
          widget.names.contains(title)) {
        return '请输入不重复且不含逗号的名称。';
      }
      if (origin == 'inline' && _splitLines(payload).isEmpty) return '请添加规则内容。';
      if (origin == 'http') {
        if ((raw == null && old['originalName'] == null) ||
            raw != null && Uri.tryParse(raw)?.scheme != 'https') {
          return '请填写完整 HTTPS 规则集地址。';
        }
        if (seconds < 3600 || seconds > 31536000) {
          return '更新间隔应在 1 小时到 365 天之间。';
        }
      }
      return null;
    }

    final issue = validate();
    if (issue != null) {
      setState(() => error = issue);
      return;
    }
    Navigator.pop(context, <String, dynamic>{
      'name': title,
      'type': origin,
      'behavior': behavior,
      if (old['originalName'] != null) 'originalName': old['originalName'],
      if (origin == 'inline')
        'payload': _splitLines(payload)
      else ...{
        'format': format,
        'interval': seconds,
        'url': ?raw,
      },
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    insetPadding: const EdgeInsets.all(14),
    title: Text(widget.original == null ? '新增规则集' : '编辑规则集'),
    content: SizedBox(
      width: 500,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.original == null)
            _input('规则集名称', name, (v) => name = v)
          else
            Text(name, style: TextStyle(color: context.fl.primary)),
          space,
          _dropdown('规则来源', origin, {
            'inline': '本地输入',
            'http': 'HTTPS 更新',
          }, (v) => setState(() => origin = v)),
          space,
          _dropdown(
            '规则分类',
            behavior,
            {'domain': '域名', 'ipcidr': 'IP 网段', 'classical': '混合条件'},
            (v) => setState(() {
              behavior = v;
              if (v == 'classical' && format == 'mrs') format = 'yaml';
            }),
          ),
          space,
          if (origin == 'inline') ...[
            Text(switch (behavior) {
              'domain' => '精确域名或 +.example.com（含所有子域名）',
              'ipcidr' => '例如 192.0.2.0/24',
              _ => '填写 DOMAIN、DOMAIN-SUFFIX、DOMAIN-KEYWORD、PROCESS-NAME、IP-CIDR、IP-CIDR6 或 DST-PORT，例如 DOMAIN,example.com。无需目标。',
            }, style: context.fl.compact),
            space,
            _multiInput('规则内容，每行一条', payload, (v) => payload = v),
          ] else ...[
            Text(
              '仅使用可信来源。应用后内核会定期下载。已保存的地址不会显示，留空则沿用。',
              style: context.fl.compact,
            ),
            space,
            _secretInput('HTTPS 规则集地址', (v) => address = v),
            space,
            KeyedSubtree(
              key: ValueKey(behavior),
              child: _dropdown('文件格式', format, {
                'yaml': 'YAML',
                'text': '纯文本',
                if (behavior != 'classical') 'mrs': 'MRS',
              }, (v) => format = v),
            ),
            space,
            _input('更新间隔（秒）', interval, (v) => interval = v, number: true),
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
