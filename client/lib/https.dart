part of 'main.dart';

const _scopes = {'allow': '仅白名单', 'deny': '黑名单除外', 'all': '全部域名'};
const _bypassApi = '/api/tun/decrypt-bypass';
const _bypassLabels = {
  'cert_rejected': '客户端拒绝了代理证书',
  'closed_after_handshake': '客户端握手后断开',
  'not_http': '未识别为 HTTP 流量',
  'origin_rejected': '源站拒绝了代理连接',
  'https_proxy': '目标为 HTTPS 代理',
};

String _tlsTime(Object? value, {bool dateOnly = false}) {
  final date = value is int
      ? DateTime.fromMillisecondsSinceEpoch(value)
      : DateTime.tryParse('$value')?.toLocal();
  return date?.toString().substring(0, dateOnly ? 10 : 19) ?? '—';
}

String _scopeSummary(Json config) {
  final mode = config['mode'];
  final hosts = (config[mode] as List? ?? []).join('、');
  if (mode == 'all') return '抓包范围内的全部域名';
  final label = _scopes[mode];
  return hosts.isEmpty ? '$label · 未填写域名' : '$label · $hosts';
}

class _HttpsPage extends StatefulWidget {
  const _HttpsPage({
    required this.gateway,
    required this.running,
    required this.capture,
    required this.onCapture,
    required this.onChange,
    required this.confirm,
    required this.notify,
  });
  final Gateway gateway;
  final bool running;
  final String capture;
  final VoidCallback onCapture;
  final Future<void> Function() onChange;
  final Future<bool> Function(String, String, String) confirm;
  final ValueChanged<String> notify;

  @override
  State<_HttpsPage> createState() => _HttpsPageState();
}

class _HttpsPageState extends State<_HttpsPage> with WidgetsBindingObserver {
  Gateway get api => widget.gateway;
  Json? config, ca;
  List<Json> direct = [], diagnostics = [], certs = [];
  bool busy = false;
  String error = '';
  Timer? timer;
  bool polling = false;
  int generation = 0;
  bool get enabled => config?['enabled'] == true;
  bool get capturing => widget.running && widget.capture != 'off';
  bool get android => Gateway.mobileHost || ca?['android'] == true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
    timer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!busy &&
          !polling &&
          capturing &&
          ModalRoute.of(context)?.isCurrent == true) {
        poll();
      }
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (Gateway.mobileHost && state == AppLifecycleState.resumed && !busy) {
      load();
    }
  }

  Future<void> poll() async {
    if (api.remote) return;
    final version = generation;
    polling = true;
    try {
      final results = await Future.wait([
        api.list(_bypassApi),
        api.list('/flowlens/https/diagnostics'),
      ]);
      if (!mounted || version != generation) return;
      setState(() {
        direct = results[0];
        diagnostics = results[1];
      });
    } catch (_) {
      if (mounted && version == generation) {
        setState(() => error = '诊断更新失败，请刷新重试。');
      }
    } finally {
      polling = false;
    }
  }

  Future<void> load() async {
    if (!mounted || api.remote || busy) return;
    setState(() {
      busy = true;
      generation++;
      error = '';
      // The installed certificate may have changed in Android settings.
      ca = null;
    });
    final failures = <String>[];
    Future<void> fetch(String label, Future<void> Function() get) async {
      try {
        await get();
      } catch (_) {
        failures.add(label);
      }
    }

    await Future.wait([
      fetch('解密范围', () async {
        config = await api.read('/flowlens/https');
      }),
      fetch('根证书', () async {
        ca = await api.caStatus();
      }),
      fetch('服务端证书', () async {
        certs = await api.list('/api/server-certs');
      }),
      poll(),
    ]);
    if (mounted) {
      setState(() {
        busy = false;
        if (failures.isNotEmpty) error = '无法读取${failures.join('、')}，请刷新重试。';
      });
    }
  }

  Future<void> run(Future<void> Function() action) async {
    if (!mounted || busy || api.remote) return;
    setState(() {
      busy = true;
      generation++;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) widget.notify('$e');
    } finally {
      if (mounted) {
        setState(() => busy = false);
        await load();
      }
    }
  }

  Future<void> change({bool? enable}) async {
    if (busy || config == null) return;
    Json draft = {...config!, 'enabled': enable ?? enabled};
    final mode = draft['mode'];
    if (enable == null ||
        (enable && mode != 'all' && (draft[mode] as List? ?? []).isEmpty)) {
      final result = await showDialog<Json>(
        context: context,
        builder: (_) => _ScopeDialog(draft),
      );
      if (result == null || !mounted) return;
      draft = result;
    }
    if (draft['enabled'] == true) {
      final approved = await widget.confirm(
        '确认 HTTPS 调试范围',
        '${_scopeSummary(draft)}\n\n解密后可查看请求和响应，内容可能包含登录凭据与个人信息。只对已获授权的测试流量启用。更改设置会断开当前抓包连接。',
        '已获授权，启用',
      );
      if (!approved || !mounted) return;
    }
    await run(() async {
      final Json updated = await api.post('/flowlens/https', draft);
      if (!mounted) return;
      setState(() => config = updated);
      await widget.onChange();
    });
  }

  Future<void> install() async {
    final active = ca!;
    final note = Gateway.harmony
        ? '下一步将打开鸿蒙系统证书安装界面。若当前系统不支持，请导出公开证书后在系统设置中手动安装。'
        : Gateway.mobileHost
        ? 'Android 11 及以上需在系统安全设置中选择“安装证书 → CA 证书”，再选下载目录里的公开证书。返回后请重新检测。'
        : '将公开根证书安装到当前 Windows 用户的受信任根证书存储。';
    if (!await widget.confirm(
      '信任 FlowLens 根证书？',
      '$note\n\n使用此信任库的应用将接受它签发的站点证书。只在受控测试环境使用，结束调试后请从系统移除不再需要的信任。\n\nSHA-256\n${active['sha256']}',
      Gateway.mobileHost ? '继续安装' : '确认安装',
    )) {
      return;
    }
    await run(() async {
      final result = await api.installCA(active);
      if (mounted) widget.notify(result);
    });
  }

  Future<void> export() => run(() async {
    final path = await api.save(har: false);
    if (mounted) widget.notify('公开证书已保存到 $path');
  });

  Future<void> retry([String? host]) async {
    if (host == null &&
        !await widget.confirm(
          '清空自动直通名单？',
          '后续新连接会按解密范围重新尝试。未信任代理证书的客户端可能再次握手失败。',
          '清空名单',
        )) {
      return;
    }
    await run(() async {
      final path = host == null
          ? _bypassApi
          : '$_bypassApi/${Uri.encodeComponent(host)}';
      await api.read(path, method: 'DELETE');
      if (mounted) widget.notify('已移出直通名单。请在应用中重新发起请求。');
    });
  }

  Future<void> importCert() async {
    if (!await widget.confirm(
      '选择服务端证书',
      '仅用于自有测试服务。请先选择 PEM 证书链文件，再选择配套的未加密 PEM 私钥。每个文件最多 2 MiB。不要使用生产私钥。',
      '选择证书',
    )) {
      return;
    }
    await run(() async {
      try {
        final imported = await api.importServerCert(() async {
          if (!mounted) return false;
          return widget.confirm(
            '选择配套私钥',
            '选定后将立即导入本机内核。证书和私钥仅在本次内核运行期间使用，域名集合相同的条目会被替换。',
            '选择私钥并导入',
          );
        });
        if (mounted && imported) widget.notify('已导入测试服务证书。');
      } on FormatException catch (e) {
        if (mounted) widget.notify(e.message);
      } catch (_) {
        if (mounted) widget.notify('导入失败，请检查文件权限、证书有效期与密钥是否匹配。');
      }
    });
  }

  Future<void> removeCert(Json row) async {
    if (!await widget.confirm(
      '移除服务端证书？',
      '后续连接将按规则选择其他匹配证书或由 FlowLens 动态签发。\n\n${row['hosts'].join('、')}',
      '确认移除',
    )) {
      return;
    }
    await run(() async {
      await api.read(
        '/api/server-certs?id=${Uri.encodeQueryComponent(row['id'])}',
        method: 'DELETE',
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final mobile = MediaQuery.sizeOf(context).width < 750;
    return LayoutBuilder(
      builder: (context, constraints) {
        final dual = constraints.maxWidth >= 930;
        return ListView(
          padding: EdgeInsets.all(mobile ? 16 : 24),
          children: [
            Row(
              children: [
                Expanded(child: heading(mobile ? 'HTTPS 调试' : '解密与信任')),
                TextButton.icon(
                  onPressed: busy ? null : load,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('刷新检测'),
                ),
              ],
            ),
            if (busy) const LinearProgressIndicator(minHeight: 2),
            if (error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  error,
                  style: context.fl.compact.copyWith(color: context.fl.danger),
                ),
              ),
            if (dual)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: options()),
                  const SizedBox(width: 16),
                  Expanded(child: trust()),
                ],
              )
            else ...[
              options(),
              trust(),
            ],
            box([
              Row(
                children: [
                  Expanded(child: Text('自动直通 · ${direct.length}')),
                  TextButton(
                    onPressed: busy || direct.isEmpty ? null : retry,
                    child: const Text('清空名单'),
                  ),
                ],
              ),
              Text(
                android && direct.isNotEmpty
                    ? '直通时无法查看 HTTPS 明文。修复后点「重试」，移除所有应用对该主机和端口的直通记录，再从应用发起新请求。'
                    : android && diagnostics.any((r) => r['code'] == 'bypass')
                    ? '最近诊断中有直通记录，当前名单已空。请在应用中新建连接。'
                    : '移出名单后，下次新连接会按当前解密范围重试。',
                style: context.fl.compact,
              ),
              if (direct.isNotEmpty)
                entries(
                  direct,
                  (r) => ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(r['host'], style: mono),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (r['process'] case String name when name.isNotEmpty)
                          Text(name, style: context.fl.compact),
                        Text(
                          '${_bypassLabels[r['reason']] ?? r['reason']}\n${_tlsTime(r['since'])}',
                          style: context.fl.compact,
                        ),
                      ],
                    ),
                    trailing: TextButton(
                      onPressed: busy ? null : () => retry(r['host']),
                      child: const Text('重试'),
                    ),
                  ),
                ),
            ]),
            box([
              Text('最近诊断 · ${diagnostics.length}'),
              space,
              if (diagnostics.isEmpty)
                Text(
                  '还没有 TLS 记录。启动代理并打开抓包后，请在测试应用里新建连接。',
                  style: context.fl.compact,
                )
              else
                entries(diagnostics, (r) {
                  final color = switch (r['code']) {
                    'decrypted' => context.fl.primary,
                    'client_rejected' ||
                    'client_handshake' ||
                    'issue_failed' ||
                    'origin_cert' ||
                    'origin_rejected' ||
                    'origin_failed' => context.fl.danger,
                    _ => context.fl.muted,
                  };
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 12,
                          runSpacing: 3,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(r['host'] ?? '—', style: mono),
                            Text(_tlsTime(r['at']), style: context.fl.compact),
                          ],
                        ),
                        if (r['process'] case String name when name.isNotEmpty)
                          Text(name, style: context.fl.compact),
                        Text(
                          r['reason'] ?? '',
                          style: context.fl.compact.copyWith(color: color),
                        ),
                      ],
                    ),
                  );
                }),
            ]),
            box([
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text('服务端证书 · ${certs.length}'),
                subtitle: Text(
                  '高级选项，仅用于自有测试服务。常规抓包无需导入。',
                  style: context.fl.compact,
                ),
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '仅在本次内核运行期间使用。匹配域名时优先出示导入的证书。',
                    style: context.fl.compact,
                  ),
                  if (certs.isNotEmpty)
                    entries(
                      certs,
                      (r) => ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          (r['hosts'] as List).join('、'),
                          style: mono,
                        ),
                        subtitle: Text(
                          '${r['issuer']}  ·  ${_tlsTime(r['notAfter'], dateOnly: true)} 到期\nSHA-256  ${r['id']}',
                          style: context.fl.compact,
                        ),
                        trailing: IconButton(
                          tooltip: '移除服务端证书',
                          onPressed: busy ? null : () => removeCert(r),
                          icon: Icon(
                            Icons.delete_outline,
                            color: context.fl.danger,
                          ),
                        ),
                      ),
                    ),
                  space,
                  OutlinedButton.icon(
                    onPressed: busy ? null : importCert,
                    icon: const Icon(Icons.file_open_outlined, size: 18),
                    label: const Text('导入服务端证书'),
                  ),
                ],
              ),
            ]),
          ],
        );
      },
    );
  }

  Widget entries(List<Json> rows, Widget Function(Json) entry) =>
      ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 310),
        child: ListView.separated(
          primary: false,
          shrinkWrap: true,
          itemCount: rows.length,
          separatorBuilder: (_, _) => divider,
          itemBuilder: (_, i) => entry(rows[i]),
        ),
      );

  Widget options() => box([
    SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('HTTPS 解密'),
      value: enabled,
      onChanged: busy || config == null ? null : (v) => change(enable: v),
      subtitle: Text(
        enabled
            ? capturing
                  ? '已启用 · 对新连接生效'
                  : '已暂停 · 启动代理并抓包后生效'
            : '关闭时，HTTPS 保持加密。',
        style: context.fl.compact.copyWith(
          color: enabled && capturing ? context.fl.primary : context.fl.muted,
        ),
      ),
    ),
    divider,
    ListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('解密范围'),
      subtitle: Text(
        config == null ? '—' : _scopeSummary(config!),
        style: context.fl.compact,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: busy || config == null ? null : () => change(),
    ),
    divider,
    ListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('抓包范围'),
      subtitle: Text(switch (widget.capture) {
        'all' => '全局抓包',
        'scope' => '指定抓包',
        _ => '未抓包',
      }, style: context.fl.compact),
      trailing: const Icon(Icons.chevron_right),
      onTap: busy ? null : widget.onCapture,
    ),
    Text('仅解密同时符合抓包与解密范围的连接。内核退出后保留范围，解密开关恢复关闭。', style: context.fl.compact),
  ]);

  List<Widget> androidTrustHelp() {
    // Bypass can also result from upstream or protocol errors. Only attribute
    // rejection to a client when the engine reported it for this host:port.
    final rejected = {
      for (final row in direct)
        if (row['reason'] == 'cert_rejected') row['host'],
      for (final row in diagnostics)
        if (row['code'] == 'client_rejected') row['host'],
    };
    if (rejected.isEmpty) return [];
    final mixed = diagnostics.where((row) {
      final host = row['host'];
      return row['code'] == 'decrypted' &&
          host is String &&
          host.contains(':') &&
          rejected.contains(host);
    }).firstOrNull;
    return [
      space,
      Text(
        '近期有应用拒绝了代理证书',
        style: context.fl.compact.copyWith(color: context.fl.danger),
      ),
      if (mixed != null)
        Text(
          '${mixed['host']} 也曾成功解密。访问同一目标的连接可能来自不同客户端。',
          style: context.fl.compact,
        ),
      Text(
        '核对这台手机上的 SHA-256 指纹。仅在自有应用的调试版本中信任本机导出的公开根证书，正式版保留证书校验。',
        style: context.fl.compact,
      ),
    ];
  }

  Widget trust() {
    final current = ca;
    if (current == null) {
      return box([
        const Text('本机根证书'),
        space,
        Text(busy ? '正在检测…' : '状态未知，请刷新检测。', style: context.fl.compact),
      ]);
    }
    final trusted = current['trusted'] == true;
    final valid = current['valid'] == true;
    final label = !valid
        ? '证书无效或已过期'
        : trusted
        ? (android ? '手机已安装' : '本机已信任')
        : current['trusted'] == false
        ? (android ? '手机未检测到此证书' : '本机未信任')
        : '信任状态未知';
    return box([
      Wrap(
        spacing: 12,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text('本机根证书'),
          Text(
            label,
            style: context.fl.compact.copyWith(
              color: trusted && valid ? context.fl.primary : context.fl.danger,
            ),
          ),
        ],
      ),
      space,
      Text(
        '${current['name']} · ${_tlsTime(current['notAfter'], dateOnly: true)} 到期',
        style: context.fl.compact,
      ),
      space,
      Text('SHA-256 指纹', style: context.fl.compact),
      SelectableText(current['sha256'], style: mono),
      if ((current['oldCount'] ?? 0) > 0)
        Text(
          '另有 ${current['oldCount']} 张同名证书。请核对上方指纹。',
          style: context.fl.compact.copyWith(color: context.fl.secondary),
        ),
      space,
      if ((current['detail'] ?? '').isNotEmpty)
        Text(current['detail'], style: context.fl.compact),
      if (!android)
        Text('目标应用也需信任此证书。使用独立证书库的应用可能仍会拒绝连接。', style: context.fl.compact)
      else if (valid) ...[
        if ((current['detail'] ?? '').isEmpty)
          Text('即使系统已安装根证书，应用仍可能拒绝它。', style: context.fl.compact),
        ...androidTrustHelp(),
      ],
      space,
      Wrap(
        spacing: 10,
        runSpacing: 6,
        children: [
          if (!trusted && current['manual'] != true)
            FilledButton.icon(
              onPressed: busy || !valid ? null : install,
              icon: const Icon(Icons.add_moderator_outlined, size: 17),
              label: const Text('安装根证书'),
            ),
          OutlinedButton.icon(
            onPressed: busy ? null : export,
            icon: const Icon(Icons.download_outlined, size: 18),
            label: const Text('导出公开证书'),
          ),
        ],
      ),
    ]);
  }
}

class _ScopeDialog extends StatefulWidget {
  const _ScopeDialog(this.initial);
  final Json initial;
  @override
  State<_ScopeDialog> createState() => _ScopeDialogState();
}

class _ScopeDialogState extends State<_ScopeDialog> {
  late String mode = widget.initial['mode'];
  late final fields = {
    for (final name in ['allow', 'deny'])
      name: TextEditingController(
        text: (widget.initial[name] as List? ?? []).join('\n'),
      ),
  };
  String? error;

  @override
  void dispose() {
    for (final field in fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  void save() {
    final active = widget.initial['enabled'] == true;
    final lists = {
      for (final field in fields.entries)
        field.key: field.value.text
            .split(RegExp(r'[,，\s]+'))
            .where((s) => s.isNotEmpty)
            .toSet()
            .toList(),
    };
    if (active && mode != 'all' && lists[mode]!.isEmpty) {
      setState(() => error = '启用该范围至少需要一个域名。');
      return;
    }
    Navigator.pop(context, <String, dynamic>{
      'mode': mode,
      'enabled': active,
      ...lists,
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: const EdgeInsets.all(16),
    scrollable: true,
    title: const Text('选择解密范围'),
    content: SizedBox(
      width: 490,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final option in _scopes.entries)
                ChoiceChip(
                  selected: mode == option.key,
                  label: Text(option.value),
                  onSelected: (_) => setState(() {
                    mode = option.key;
                    error = null;
                  }),
                ),
            ],
          ),
          space,
          if (mode == 'all')
            const Text('抓包范围内的全部 HTTPS 连接都将尝试解密，可能包含敏感数据。')
          else ...[
            Text(mode == 'allow' ? '只解密列表中的域名。' : '以下域名保持加密，其他域名均尝试解密。'),
            space,
            TextField(
              key: ValueKey(mode),
              controller: fields[mode],
              style: mono,
              autocorrect: false,
              enableSuggestions: false,
              minLines: 4,
              maxLines: 7,
              decoration: InputDecoration(
                hintText: 'api.example.test\n*.example.test',
                errorText: error,
              ),
              onChanged: (_) {
                if (error != null) setState(() => error = null);
              },
            ),
            space,
            Text(
              '每行一个域名或 IP，也可用逗号分隔。*.example.test 包含根域名和各级子域名。',
              style: context.fl.compact,
            ),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: save,
        child: Text(widget.initial['enabled'] == true ? '下一步' : '保存范围'),
      ),
    ],
  );
}
