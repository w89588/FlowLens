part of 'main.dart';

extension _NodeActions on _MihomoState {
  List<Json> get localNodes => _maps(cfg['local-proxies']);

  Future<void> openLibrary() async {
    if (draft.dirty &&
        !await widget.confirm(
          '进入配置库？',
          '切换、回滚或更新当前配置会清除未应用的草稿。仅浏览时会保留草稿。',
          '继续',
        )) {
      return;
    }
    if (!mounted) return;
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => LibraryPage(gateway: widget.gateway)),
    );
    if (!mounted || changed != true) return;
    await reload(discard: true);
    if (mounted) await widget.onApplied();
  }

  Future<void> editNode([Json? node]) async {
    final next = await showDialog<Json>(
      context: context,
      builder: (_) => _LocalNodeEditor(
        original: node,
        names: targets.toSet()..remove(node?['name']),
      ),
    );
    if (!mounted || next == null) return;
    final updated = localNodes.toList();
    if (node == null) {
      updated.insert(0, next);
    } else {
      updated[updated.indexOf(node)] = next;
    }
    mutate(() {
      draft.edit('local-proxies', updated);
      if (node != null && node['name'] != next['name']) {
        final String before = node['name'], after = next['name'];
        final changed = groups.toList();
        for (int i = 0; i < changed.length; i++) {
          final items = _strings(changed[i]['proxies']);
          if (items.contains(before)) {
            changed[i] = {
              ...changed[i],
              'proxies': [for (final p in items) p == before ? after : p],
            };
          }
        }
        draft.edit(_miGroups, changed);
        final revised = rules.toList();
        var touched = false;
        for (int i = 0; i < revised.length; i++) {
          final parts = revised[i].split(',');
          if (parts.first.trim().toUpperCase() == 'SUB-RULE') continue;
          var idx = parts.length - 1;
          while (idx > 1 &&
              const {'no-resolve', 'src'}.contains(parts[idx].trim())) {
            idx--;
          }
          if (idx > 0 && parts[idx].trim() == before) {
            parts[idx] = after;
            revised[i] = parts.join(',');
            touched = true;
          }
        }
        if (touched) draft.edit('rules', revised);
      }
    });
  }

  Future<void> deleteNode(Json node) async {
    if (!await widget.confirm(
          '删除本地节点？',
          '将从草稿移除「${node['name']}」。如有策略组或规则引用此节点，请同步调整后再应用。',
          '移除',
        ) ||
        !mounted) {
      return;
    }
    mutate(
      () => draft.edit('local-proxies', localNodes.toList()..remove(node)),
    );
  }

  Future<void> importNodes() async {
    if (draft.dirty) {
      widget.notify('批量导入将单独应用，请先应用或放弃当前草稿。');
      return;
    }
    if (!await widget.confirm(
          '从剪贴板批量导入？',
          '支持 Clash YAML 的 proxies 列表和 JSON 数组，可用 HTTP、SOCKS5、SS、Trojan、VMess 和 VLESS 基础参数。每次不超过 1 MiB。\n\n仅读取一次，预检通过后再确认。不显示原文。认证信息会随本机配置保存，导入后请清理剪贴板。',
          '读取并预检',
        ) ||
        !mounted) {
      return;
    }
    Json? request;
    List<Json>? preview;
    await task(() async {
      final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      if (text == null ||
          text.trim().isEmpty ||
          utf8.encode(text).length > 1 << 20) {
        throw Exception('剪贴板为空或超过 1 MiB');
      }
      request = {
        'revision': draft.base?['revision'],
        'checkOnly': true,
        'changes': {'node-import': text},
      };
      final Json result = await widget.gateway.post('/procs/config', request);
      preview = _maps(result['local-proxies']).skip(localNodes.length).toList();
    });
    if (!mounted || preview == null || request == null || preview!.isEmpty) {
      return;
    }
    final sample = preview!
        .take(5)
        .map((p) => '${p['name']} · ${p['type']}')
        .join('\n');
    if (!await widget.confirm(
          '导入 ${preview!.length} 个本地节点？',
          '$sample${preview!.length > 5 ? '\n…' : ''}\n\n将追加到当前配置并重新加载内核。同一订阅更新时会保留这些节点。',
          '确认导入',
        ) ||
        !mounted) {
      return;
    }
    await task(() async {
      request!['checkOnly'] = false;
      final Json applied = await widget.gateway.post('/procs/config', request);
      draft.replace(applied);
      if (!mounted) return;
      widget.notify('已导入 ${preview!.length} 个节点');
      await widget.onApplied();
    });
  }
}

const _nodeTypes = {
  'http': 'HTTP',
  'socks5': 'SOCKS5',
  'ss': 'Shadowsocks',
  'trojan': 'Trojan',
  'vmess': 'VMess',
  'vless': 'VLESS',
};

Widget _secretInput(
  String label,
  ValueChanged<String> onChanged, {
  String? hint,
}) => TextFormField(
  key: ValueKey(label),
  obscureText: true,
  enableSuggestions: false,
  autocorrect: false,
  enableIMEPersonalizedLearning: false,
  keyboardType: TextInputType.visiblePassword,
  decoration: InputDecoration(labelText: label, hintText: hint),
  onChanged: onChanged,
);

class _LocalNodeEditor extends StatefulWidget {
  const _LocalNodeEditor({required this.original, required this.names});
  final Json? original;
  final Set<String> names;
  @override
  State<_LocalNodeEditor> createState() => _LocalNodeEditorState();
}

class _LocalNodeEditorState extends State<_LocalNodeEditor> {
  Json get old => widget.original ?? const {};
  late String type = old['type'] ?? 'http',
      name = old['name'] ?? '',
      host = old['server'] ?? '',
      port = '${old['port'] ?? ''}';
  late String cipher =
          old['cipher'] ?? (type == 'vmess' ? 'auto' : 'aes-256-gcm'),
      sni = old['sni'] ?? old['servername'] ?? '';
  late bool tls = old['tls'] == true, udp = old['udp'] == true;
  bool clear = false;
  String? error;
  final Json secrets = {};
  bool get basic => type == 'http' || type == 'socks5';
  bool get uuid => type == 'vmess' || type == 'vless';
  List<String> get credentials =>
      uuid ? ['uuid'] : [if (basic) 'username', 'password'];

  void save() {
    final n = int.tryParse(port);
    String? validation() {
      if (name.trim().isEmpty ||
          name.contains(',') ||
          widget.names.contains(name.trim())) {
        return '名称不能为空、重复或含逗号。';
      }
      if (host.trim().isEmpty || RegExp(r'[\s/@?#\\]').hasMatch(host.trim())) {
        return '请填写服务器域名或 IP，端口单独填写。';
      }
      if (n == null || n < 1 || n > 65535) return '端口范围为 1 至 65535。';
      if (!basic &&
          old['originalName'] == null &&
          credentials.any((k) => (secrets[k] ?? old[k] ?? '').isEmpty)) {
        return '请填写认证信息。';
      }
      return null;
    }

    final issue = validation();
    if (issue != null) {
      setState(() => error = issue);
      return;
    }
    Navigator.pop(context, <String, dynamic>{
      if (old['originalName'] != null) 'originalName': old['originalName'],
      'name': name.trim(),
      'server': host.trim(),
      'port': n,
      'type': type,
      if (type != 'http') 'udp': udp,
      if (basic || uuid) 'tls': tls,
      if (type != 'socks5' &&
          (tls || type == 'trojan') &&
          sni.trim().isNotEmpty)
        (uuid ? 'servername' : 'sni'): sni.trim(),
      if (type == 'ss' || type == 'vmess') 'cipher': cipher,
      if (type == 'vmess') 'alterId': old['alterId'] ?? 0,
      for (final key in credentials)
        if (clear)
          key: ''
        else if ((secrets[key] ?? '') != '')
          key: secrets[key]
        else if (old[key] != null)
          key: old[key],
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    insetPadding: const EdgeInsets.all(14),
    title: Text(widget.original == null ? '新增本地节点' : '编辑本地节点'),
    content: SizedBox(
      width: 490,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('仅保存在本机当前配置中。同一订阅刷新后保留。请妥善保管配置文件。', style: compact),
          space,
          _input('节点名称', name, (v) => name = v),
          space,
          if (widget.original == null)
            _dropdown(
              '节点协议',
              type,
              _nodeTypes,
              (v) => setState(() {
                type = v;
                cipher = type == 'vmess' ? 'auto' : 'aes-256-gcm';
                tls = type == 'vmess' || type == 'vless';
                clear = false;
                sni = '';
                secrets.clear();
              }),
            )
          else
            Text('节点协议 · ${_nodeTypes[type]}', style: compact),
          space,
          _input('服务器域名或 IP', host, (v) => host = v),
          space,
          _input('端口', port, (v) => port = v, number: true),
          if (type == 'ss' || type == 'vmess') ...[
            space,
            KeyedSubtree(
              key: ValueKey(type),
              child: _dropdown('加密算法', cipher, {
                if (type == 'vmess') 'auto': '自动',
                for (final s in [
                  'aes-128-gcm',
                  if (type == 'vmess')
                    'chacha20-poly1305'
                  else ...[
                    'aes-256-gcm',
                    'chacha20-ietf-poly1305',
                    '2022-blake3-aes-128-gcm',
                    '2022-blake3-aes-256-gcm',
                    '2022-blake3-chacha20-poly1305',
                  ],
                ])
                  s: s,
              }, (v) => cipher = v),
            ),
          ],
          if (basic || uuid)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('使用 TLS'),
              value: tls,
              onChanged: (b) => setState(() => tls = b),
            ),
          if (type == 'trojan' || (tls && type != 'socks5')) ...[
            space,
            _input('TLS 服务器名称（选填）', sni, (v) => sni = v),
          ],
          if (type != 'http')
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('允许 UDP'),
              value: udp,
              onChanged: (b) => setState(() => udp = b),
            ),
          if (widget.original != null) ...[
            const Text('认证信息留空则沿用。更改服务器地址、端口或 TLS 设置后，请重新填写。', style: compact),
            if (basic)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('移除已保存的认证信息'),
                value: clear,
                onChanged: (b) => setState(() {
                  clear = b == true;
                  secrets.clear();
                }),
              ),
          ],
          if (!clear)
            for (final key in credentials) ...[
              space,
              KeyedSubtree(
                key: ValueKey('$type/$key'),
                child: _secretInput(switch (key) {
                  'uuid' => 'UUID',
                  'username' => '用户名（选填）',
                  _ => basic ? '密码（选填）' : '密码',
                }, (v) => secrets[key] = v),
              ),
            ],
          if (error != null) Text(error!, style: compact.copyWith(color: red)),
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
