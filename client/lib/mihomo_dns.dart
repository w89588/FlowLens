part of 'main.dart';

extension _DnsActions on _MihomoState {
  Future<void> testDns() async {
    if (widget.gateway.remote) return;
    String domain = '', issue = '';
    Json? result;
    bool checking = false;
    await showDialog<void>(
      context: context,
      builder: (outer) => StatefulBuilder(
        builder: (c, refresh) {
          Future<void> lookup() async {
            if (checking) return;
            if (domain.trim().isEmpty) {
              refresh(() => issue = '请先填写域名。');
              return;
            }
            refresh(() {
              checking = true;
              issue = '';
              result = null;
            });
            try {
              final Json data = await widget.gateway.post('/flowlens/dns-test', {
                'domain': domain.trim(),
              });
              if (!c.mounted) return;
              result = data;
            } catch (e) {
              issue = e.toString().replaceFirst('Exception: ', '');
            } finally {
              if (c.mounted) refresh(() => checking = false);
            }
          }

          return AlertDialog(
            insetPadding: const EdgeInsets.all(14),
            scrollable: true,
            title: const Text('DNS 测试'),
            content: SizedBox(
              width: 518,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '仅测试当前生效的配置。点击开始后会查询此域名，可能使用系统 DNS，不会应用草稿。',
                    style: context.fl.compact,
                  ),
                  space,
                  TextFormField(
                    enabled: !checking,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: '待解析域名',
                      hintText: 'example.com',
                    ),
                    onChanged: (s) {
                      domain = s;
                      if (result != null || issue.isNotEmpty) {
                        refresh(() {
                          result = null;
                          issue = '';
                        });
                      }
                    },
                    onFieldSubmitted: (_) => lookup(),
                  ),
                  if (checking) ...[space, const LinearProgressIndicator()],
                  if (issue.isNotEmpty) ...[
                    space,
                    Text(issue, style: TextStyle(color: context.fl.danger)),
                  ],
                  if (result case final data?) ...[space, _DnsTestResult(data)],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('关闭'),
              ),
              FilledButton(
                onPressed: checking ? null : lookup,
                child: const Text('开始解析'),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget dnsPolicyCard(Json current) {
    final policies = _maps(current['nameserver-policy']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        heading('分域名与备用解析'),
        box([
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('分域名 DNS'),
            subtitle: Text(
              '${policies.length} 条策略，按列表顺序保存。',
              style: context.fl.compact,
            ),
            onTap: editDnsPolicies,
            trailing: const Icon(Icons.chevron_right),
          ),
          divider,
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('备用条件'),
            subtitle: Text(
              _strings(current['fallback']).isEmpty
                  ? '先配置备用解析服务器以启用这些条件。'
                  : '按地区、网段或域名决定是否采用备用结果。',
              style: context.fl.compact,
            ),
            onTap: editFallback,
            trailing: const Icon(Icons.chevron_right),
          ),
        ]),
        space,
      ],
    );
  }

  Future<void> editDnsPolicies() async {
    final rows = _maps(cfg['dns']['nameserver-policy']).toList();
    final accepted = await showDialog<bool>(
      context: context,
      builder: (outer) => StatefulBuilder(
        builder: (c, refresh) {
          Future<void> edit([int? index]) async {
            String domain = index == null ? '' : rows[index]['domain'];
            String servers = index == null
                ? ''
                : _strings(rows[index]['servers']).join('\n');
            String? error;
            final result = await showDialog<Json>(
              context: c,
              builder: (_) => StatefulBuilder(
                builder: (inner, update) {
                  void save() {
                    final key = domain.trim(), values = _splitLines(servers);
                    if (key.isEmpty ||
                        values.isEmpty ||
                        rows.asMap().entries.any(
                          (row) =>
                              row.key != index &&
                              row.value['domain'].toString().toLowerCase() ==
                                  key.toLowerCase(),
                        )) {
                      update(() => error = '域名不能为空或重复，且至少填写一台服务器。');
                      return;
                    }
                    Navigator.pop(inner, <String, dynamic>{
                      'domain': key,
                      'servers': values,
                    });
                  }

                  return AlertDialog(
                    scrollable: true,
                    insetPadding: const EdgeInsets.all(14),
                    title: Text(index == null ? '新增域名策略' : '编辑域名策略'),
                    content: SizedBox(
                      width: 450,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            '支持精确域名、+.example.com、geosite:cn 或 rule-set:规则集名。',
                            style: context.fl.compact,
                          ),
                          space,
                          _input('匹配域名', domain, (s) => domain = s),
                          space,
                          _multiInput(
                            '解析服务器，每行一个',
                            servers,
                            (s) => servers = s,
                            hint: '192.0.2.53',
                          ),
                          if (error != null)
                            Text(
                              error!,
                              style: context.fl.compact.copyWith(
                                color: context.fl.danger,
                              ),
                            ),
                        ],
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(inner),
                        child: const Text('取消'),
                      ),
                      FilledButton(onPressed: save, child: const Text('确定')),
                    ],
                  );
                },
              ),
            );
            if (!c.mounted || result == null) return;
            refresh(() {
              if (index == null) {
                rows.add(result);
              } else {
                rows[index] = result;
              }
            });
          }

          return AlertDialog(
            scrollable: true,
            insetPadding: const EdgeInsets.all(14),
            title: const Text('分域名 DNS'),
            content: SizedBox(
              width: 510,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('为不同域名指定解析服务器。未命中时沿用常规设置。', style: context.fl.compact),
                  if (rows.isNotEmpty)
                    SizedBox(
                      height: 280,
                      child: ListView.builder(
                        itemCount: rows.length,
                        itemBuilder: (_, i) {
                          final item = rows[i];
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text('${i + 1} · ${item['domain']}'),
                            subtitle: Text(
                              '${_strings(item['servers']).length} 台服务器',
                              style: context.fl.compact,
                            ),
                            onTap: () => edit(i),
                            trailing: PopupMenuButton<String>(
                              tooltip: '域名策略操作',
                              onSelected: (v) => refresh(() {
                                final moved = rows.removeAt(i);
                                if (v != 'delete') {
                                  rows.insert(v == 'up' ? i - 1 : i + 1, moved);
                                }
                              }),
                              itemBuilder: (_) => [
                                if (i > 0)
                                  const PopupMenuItem(
                                    value: 'up',
                                    child: Text('上移一位'),
                                  ),
                                if (i < rows.length - 1)
                                  const PopupMenuItem(
                                    value: 'down',
                                    child: Text('下移一位'),
                                  ),
                                PopupMenuItem(
                                  value: 'delete',
                                  child: Text(
                                    '删除',
                                    style: TextStyle(color: context.fl.danger),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  space,
                  OutlinedButton.icon(
                    onPressed: () => edit(),
                    icon: const Icon(Icons.add),
                    label: const Text('新增域名策略'),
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
                onPressed: () => Navigator.pop(c, true),
                child: const Text('保存到草稿'),
              ),
            ],
          );
        },
      ),
    );
    if (mounted && accepted == true) {
      mutate(() => draft.updateDns({'nameserver-policy': rows}));
    }
  }

  Future<void> editFallback() async {
    final old =
        (cfg['dns']['fallback-filter'] as Json?) ?? const <String, dynamic>{};
    bool geo = old['geoip'] ?? true;
    String country = old['geoip-code'] ?? 'CN';
    final values = {
      for (final k in ['domain', 'geosite', 'ipcidr'])
        k: _strings(old[k]).join('\n'),
    };
    final accepted = await showDialog<bool>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (c, refresh) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(14),
          title: const Text('备用条件'),
          content: SizedBox(
            width: 485,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '匹配域名时使用备用服务器。主解析地址落入指定网段或位于首选地区之外时，采用备用结果。',
                  style: context.fl.compact,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('按解析结果的地区判断'),
                  value: geo,
                  onChanged: (b) => refresh(() => geo = b),
                ),
                if (geo) ...[
                  _input('首选地区代码', country, (v) => country = v, hint: 'CN'),
                  space,
                ],
                for (final item in [
                  ('domain', '域名，每行一个', '+.example.com'),
                  ('geosite', 'GeoSite 分类，每行一个', 'cn'),
                  ('ipcidr', 'IP 网段，每行一个', '240.0.0.0/4'),
                ]) ...[
                  _multiInput(
                    item.$2,
                    values[item.$1]!,
                    (s) => values[item.$1] = s,
                    hint: item.$3,
                  ),
                  space,
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('保存到草稿'),
            ),
          ],
        ),
      ),
    );
    if (mounted && accepted == true) {
      mutate(
        () => draft.updateDns({
          'fallback-filter': <String, dynamic>{
            'geoip': geo,
            'geoip-code': country.trim().toUpperCase(),
            for (final item in values.entries)
              item.key: _splitLines(item.value),
          },
        }),
      );
    }
  }
}
