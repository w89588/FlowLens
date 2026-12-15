part of 'main.dart';

String _captureDomainSuggestion(Json current, Json? https) {
  if (current['mode'] != 'off' ||
      current['profileId'] != null ||
      _strings(current['apps']).isNotEmpty ||
      _strings(current['hosts']).isNotEmpty ||
      current['decrypt'] != null ||
      https?['enabled'] != true ||
      https?['mode'] != 'allow') {
    return '';
  }
  final hosts = https?['allow'];
  if (hosts is! List ||
      hosts.any(
        (h) => h is! String || h.isEmpty || h.contains(RegExp(r'[,，\s]')),
      )) {
    return '';
  }
  return hosts.join(', ');
}

extension _Controls on _Desk {
  Future<Json?> form(
    String title,
    Json fields, {
    String action = '保存',
    String? hint,
    Set<String> long = const {},
    Set<String> secret = const {},
    Map<String, Future<String?> Function()> pickers = const {},
  }) async {
    final values = Json.of(fields);
    return showDialog<Json>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, change) => AlertDialog(
          insetPadding: const EdgeInsets.all(16),
          title: Text(
            title,
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
          ),
          content: SizedBox(
            width: long.isEmpty ? 440 : 730,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (hint != null) ...[
                    Text(
                      hint,
                      style: TextStyle(color: context.fl.muted, height: 1.65),
                    ),
                    space,
                  ],
                  for (final entry in fields.entries) ...[
                    if (entry.value is bool)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(entry.key),
                        value: values[entry.key],
                        onChanged: (b) => change(() => values[entry.key] = b),
                      )
                    else ...[
                      Text(entry.key, style: context.fl.compact),
                      const SizedBox(height: 5),
                      TextFormField(
                        key:
                            entry.key == '进程名或包名' ||
                                pickers.containsKey(entry.key)
                            ? ValueKey(values[entry.key])
                            : null,
                        initialValue: values[entry.key].toString(),
                        decoration: pickers.containsKey(entry.key)
                            ? InputDecoration(
                                suffixIcon: IconButton(
                                  tooltip: '选择调试工具',
                                  icon: const Icon(Icons.folder_open, size: 19),
                                  onPressed: () async {
                                    try {
                                      final path = await pickers[entry.key]!();
                                      if (c.mounted && path != null) {
                                        change(() => values[entry.key] = path);
                                      }
                                    } on PlatformException {
                                      notify('无法打开文件选择窗口，请填写完整路径。');
                                    }
                                  },
                                ),
                              )
                            : entry.key == '进程名或包名'
                            ? InputDecoration(
                                suffixIcon: IconButton(
                                  tooltip: '选择运行进程',
                                  icon: const Icon(Icons.apps, size: 19),
                                  onPressed: () async {
                                    final current = values[entry.key]
                                        .toString()
                                        .split(RegExp(r'[,，；;\n\r]+'))
                                        .map((v) => v.trim())
                                        .where((v) => v.isNotEmpty)
                                        .toList();
                                    final chosen = await chooseRunningProcesses(
                                      current,
                                    );
                                    if (c.mounted && chosen != null) {
                                      change(
                                        () => values[entry.key] = chosen.join(
                                          ', ',
                                        ),
                                      );
                                    }
                                  },
                                ),
                              )
                            : const InputDecoration(),
                        style: long.contains(entry.key)
                            ? mono
                            : const TextStyle(fontSize: 14),
                        obscureText: secret.contains(entry.key),
                        minLines: long.contains(entry.key) ? 7 : 1,
                        maxLines: long.contains(entry.key) ? 17 : 1,
                        autocorrect: false,
                        enableSuggestions: false,
                        onChanged: (s) => values[entry.key] = s,
                      ),
                    ],
                    space,
                  ],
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
              onPressed: () => Navigator.pop(c, values),
              child: Text(action),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> captureMode() async {
    if (!widget.captureOnly) {
      await openCapture();
      return;
    }
    if (remote) return;
    final android =
        Gateway.harmony || Theme.of(context).platform == TargetPlatform.android;
    String httpsHint() => status['https']?['enabled'] == true
        ? '已开启 HTTPS 解密，开始抓包后按已授权的范围解密。'
        : 'HTTPS 将保持加密。可在「HTTPS 调试」里单独开启。';
    String mode = status['capture']?['profileId'] != null ? 'apps' : capture;
    final result = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('抓包范围'),
        children: [
          for (final opt in [
            ('off', '关闭抓包', '只记录连接和分流结果'),
            ('apps', '按应用名单抓包', '只采集当前配置已勾选的应用'),
            ('scope', android ? '指定抓包 · 推荐' : '指定抓包', '按进程名、应用包名或域名筛选'),
            ('all', '全局抓包', '记录接入的可解析流量'),
          ])
            ListTile(
              leading: Icon(
                mode == opt.$1
                    ? Icons.radio_button_checked
                    : Icons.radio_button_off,
                color: context.fl.primary,
              ),
              title: Text(opt.$2),
              subtitle: Text(opt.$3),
              onTap: () => Navigator.pop(c, opt.$1),
            ),
          divider,
          ListTile(
            leading: Icon(Icons.https_outlined, color: context.fl.primary),
            title: const Text('HTTPS 调试'),
            subtitle: Text(httpsHint(), style: context.fl.compact),
            onTap: () => Navigator.pop(c, 'https'),
          ),
        ],
      ),
    );
    if (result == null || !mounted || remote) return;
    final https = httpsHint();
    if (result == 'apps') {
      final source = api;
      try {
        final Json cfg = await source.read('/flowlens/config');
        if (!mounted || remote || source != api) return;
        final apps = _strings(cfg['captureApps']);
        if (apps.isEmpty || cfg['profileId'] == null) {
          notify('请先在主窗口的 Mihomo 配置 → 应用分流中勾选抓包名单并应用。');
          return;
        }
        if (!await confirm(
          '只抓取以下 ${apps.length} 个应用？',
          '${apps.join('、')}\n\n会替换当前抓包范围。切换配置或修改名单后自动停止。仅用于已授权的应用。$https',
          '开始抓包',
        )) {
          return;
        }
        if (!mounted || remote || source != api) return;
        await command('/flowlens/capture', {
          'capture': {
            'mode': 'scope',
            'profileId': cfg['profileId'],
            'apps': apps,
          },
        });
      } catch (e) {
        if (mounted) notify('$e');
      }
      return;
    }
    if (result == 'https') {
      if (page != httpsPage) selectPage(httpsPage);
      return;
    }
    mode = result;
    if (mode == 'off') {
      await command('/flowlens/capture', {
        'capture': {'mode': mode},
      });
      return;
    }
    final Json cur = status['capture'] ?? {};
    final suggested = android && mode == 'scope'
        ? _captureDomainSuggestion(cur, status['https'])
        : '';
    String initial(String key) => (cur[key] as List? ?? []).join(', ');
    final values = await form(
      mode == 'all' ? '全局抓包' : '指定抓包',
      {
        if (mode == 'scope') '进程名或包名': initial('apps'),
        if (mode == 'scope')
          '抓包域名': suggested.isEmpty ? initial('hosts') : suggested,
      },
      action: '开始抓包',
      hint: mode == 'all'
          ? '将记录所有接入的可解析流量。$https'
          : '${suggested.isEmpty ? '' : '已填入 HTTPS 解密白名单，请核对抓包域名。\n'}多个值用逗号分隔，域名支持 *.example.com。进程和域名同时填写时须同时匹配。$https',
    );
    if (values == null || !mounted || remote) return;
    if (suggested.isNotEmpty &&
        suggested !=
            _captureDomainSuggestion(
              status['capture'] ?? {},
              status['https'],
            )) {
      notify('抓包或解密范围已变更，请重新确认。');
      return;
    }
    List<String> split(String key) => (values[key] as String? ?? '')
        .split(RegExp(key == '进程名或包名' ? r'[,，；;\n\r]+' : r'[,，\s]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    await command('/flowlens/capture', {
      'capture': {
        'mode': mode,
        'apps': split('进程名或包名'),
        'hosts': split('抓包域名'),
      },
    });
  }

  Future<void> toggleVPN(bool on) async {
    if (on && !await confirm('开启 TUN', '将接管设备网络连接。请先停用其他 VPN，避免路由冲突。', '继续')) {
      return;
    }
    await perform(() async {
      try {
        final active = await Gateway.platform.invokeMethod<bool>('vpn', on);
        if (active != on) throw Exception('系统未确认 VPN 状态，请重新检查网络入口。');
      } on PlatformException catch (error) {
        throw Exception(error.message ?? '系统 VPN 操作失败，请重试。');
      }
    });
  }

  Future<void> editProfile({bool subscription = false}) async {
    try {
      if (!subscription &&
          !await confirm(
            '打开高级 YAML？',
            '原始配置可能包含订阅凭据、节点密码和密钥。请确保屏幕没有共享或录制。',
            '显示原文',
          )) {
        return;
      }
      if (!mounted || remote) return;
      final Json p = await api.read('/flowlens/profile');
      if (!mounted) return;
      final v = await form(
        subscription ? '从订阅更新' : 'Clash 配置',
        subscription
            ? {'HTTPS 订阅地址': p['url'] ?? '', '每 6 小时更新': p['auto'] ?? false}
            : {'YAML': p['yaml']},
        long: {'YAML'},
        secret: {'HTTPS 订阅地址'},
        hint: subscription
            ? '接受可信的 Clash YAML、分享链接列表或 Base64 订阅。验证失败会保留原来的配置。'
            : '粘贴完整 Clash YAML。此处显示原始配置，保存会清除可视化覆盖项并解除定时订阅。端口和 TUN 由 FlowLens 管理。',
        action: subscription ? '下载并应用' : '验证并应用',
      );
      if (v == null || !mounted) return;
      final replacing = !subscription || v['HTTPS 订阅地址'].trim() != p['url'];
      if (replacing &&
          (p['overrides'] as Map?)?.isNotEmpty == true &&
          !await confirm(
            '替换配置来源？',
            '此操作会清除已保存的本地覆盖项，包括策略组、规则及 DNS 的修改。',
            '替换并应用',
          )) {
        return;
      }
      if (!mounted) return;
      await perform(() async {
        await api.post(
          subscription ? '/flowlens/refresh' : '/flowlens/profile',
          {
            if (p['revision'] != null) 'revision': p['revision'],
            'profile': {
              if (subscription) ...{
                'url': v['HTTPS 订阅地址'].trim(),
                'auto': v['每 6 小时更新'],
              } else
                'yaml': v['YAML'],
              'selections': p['selections'],
            },
          },
        );
        speeds.clear();
        nodes = {};
        notify('配置已生效');
      });
    } catch (e) {
      notify('$e');
    }
  }

  Widget pageBody(List<Widget> children) => ListView(
    padding: EdgeInsets.all(mobile ? 16 : 25),
    children: [if (mobile) heading(pages[page]), ...children],
  );
  Widget proxyNodes() {
    final groups = nodes.entries.where((n) => n.value['all'] is List).toList();
    return pageBody([
      Row(
        children: [
          heading('代理组'),
          const Spacer(),
          if (!remote && mobile)
            IconButton(
              onPressed: openSmartRouting,
              icon: const Icon(Icons.auto_graph_rounded),
              tooltip: '智能选路',
            )
          else if (!remote)
            TextButton.icon(
              onPressed: openSmartRouting,
              icon: const Icon(Icons.auto_graph_rounded),
              label: const Text('智能选路'),
            ),
          if (mobile)
            IconButton(
              onPressed: () => selectPage(topologyPage),
              icon: const Icon(Icons.account_tree_outlined),
              tooltip: '策略拓扑',
            )
          else
            TextButton.icon(
              onPressed: () => selectPage(topologyPage),
              icon: const Icon(Icons.account_tree_outlined),
              label: const Text('策略拓扑'),
            ),
          if (mobile)
            IconButton(
              onPressed: () => selectPage(2),
              icon: const Icon(Icons.cloud_download_outlined),
              tooltip: 'Mihomo 配置',
            )
          else
            TextButton.icon(
              onPressed: () => selectPage(2),
              icon: const Icon(Icons.cloud_download_outlined),
              label: const Text('Mihomo 配置'),
            ),
        ],
      ),
      if (groups.isNotEmpty) batchControls(groups),
      if (groups.isEmpty || nodes.length <= 6)
        box([
          const Text('使用自己的代理节点'),
          space,
          Text(
            '初次启动使用直连配置。支持粘贴 Clash YAML 或导入 HTTPS 订阅。',
            style: context.fl.compact,
          ),
          space,
          Wrap(
            children: [
              FilledButton(
                onPressed: () => selectPage(2),
                child: const Text('导入配置'),
              ),
            ],
          ),
        ]),
      for (final g in groups)
        box([
          Row(
            children: [
              Expanded(
                child: Text(
                  _nodeDisplayName(g.key),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              Text(g.value['type'] ?? '', style: context.fl.compact),
            ],
          ),
          space,
          LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final columns = ((width + 8) / 222).floor().clamp(1, 8);
              final tileWidth = (width - (columns - 1) * 8) / columns;
              return Wrap(
                runSpacing: 8,
                spacing: 8,
                children: [
                  for (final n in listedNodes(g.value))
                    Material(
                      color: g.value['now'] == n
                          ? context.fl.accentFill
                          : context.fl.canvas,
                      borderRadius: BorderRadius.circular(9),
                      child: InkWell(
                        onTap: () => command('/flowlens/select', {
                          'group': g.key,
                          'name': n,
                          'revision':
                              g.value['revision'] ?? status['libraryRevision'],
                        }),
                        borderRadius: BorderRadius.circular(9),
                        child: SizedBox(
                          width: tileWidth,
                          height: 58,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 12),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _nodeDisplayName(n),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: g.value['now'] == n
                                              ? context.fl.primary
                                              : context.fl.text,
                                          fontSize: 13,
                                        ),
                                      ),
                                      Text(
                                        speeds[n] == null
                                            ? (nodes[n]?['type'] ?? '')
                                            : speeds[n] == -1
                                            ? '超时'
                                            : '${speeds[n]} ms',
                                        style: context.fl.compact,
                                      ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  tooltip: '延迟测试',
                                  icon: const Icon(Icons.speed, size: 18),
                                  onPressed: () => perform(() async {
                                    try {
                                      speeds[n] = await api.post(
                                        '/flowlens/speed',
                                        {'name': n},
                                      );
                                    } catch (_) {
                                      speeds[n] = -1;
                                      rethrow;
                                    }
                                  }),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ]),
    ]);
  }

  Future<void> save(bool har, {List<String>? sessionIds}) async {
    if (har &&
        !await confirm('导出 HAR', '自动遮盖常见凭据，正文仍可能包含业务数据。请检查后再分享。', '导出')) {
      return;
    }
    await perform(() async {
      final path = await api.save(har: har, sessionIds: sessionIds);
      notify('已保存到 $path');
    });
  }

  Widget settings() => pageBody([
    if (!remote)
      ListTile(
        leading: Icon(Icons.monitor_heart_outlined, color: context.fl.primary),
        title: const Text('网络诊断'),
        subtitle: Text('检查连接、对比节点和查看应用流量', style: context.fl.compact),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => selectPage(networkHealthPage),
      ),
    if (!remote) appearanceSettings(),
    heading('网络入口'),
    box([
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('HTTP / SOCKS 端口'),
        trailing: Text('$actualPort', style: mono),
        subtitle: Text(
          running ? '点击复制本机代理地址，停止代理后可修改' : '下次启动时沿用此端口',
          style: context.fl.compact,
        ),
        onTap: running
            ? copyProxyAddress
            : () async {
                final v = await form('监听端口', {'端口': '$port'});
                if (v == null) return;
                final n = int.tryParse(v['端口']);
                if (n == null || n < 1024 || n > 65535) {
                  notify('请输入 1024–65535 的端口');
                  return;
                }
                await command('/flowlens/port', {'port': n});
              },
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('允许局域网连接'),
        subtitle: Text(
          '允许私网设备使用本机代理。保存后重启仍然生效，与系统代理和 TUN 独立。',
          style: context.fl.compact,
        ),
        value: lan,
        onChanged: working ? null : changeLan,
      ),
      if (kIsWeb) ...[
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('记住代理运行状态'),
          subtitle: Text(
            '飞牛应用重启时恢复代理端口和已启用的 TUN。主动停止代理后不再恢复。',
            style: context.fl.compact,
          ),
          value: status['fnRemember'] == true,
          onChanged: working
              ? null
              : (value) => command('/flowlens/startup', {'enabled': value}),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('NAS 应用代理'),
          subtitle: Text(
            '为读取代理环境变量的 NAS 应用复制配置。仅在目标应用的启动环境中生效。',
            style: context.fl.compact,
          ),
          trailing: const Icon(Icons.copy),
          onTap: () async {
            final addr = 'http://127.0.0.1:$actualPort';
            await Clipboard.setData(
              ClipboardData(
                text:
                    'export http_proxy=$addr https_proxy=$addr all_proxy=socks5h://127.0.0.1:$actualPort no_proxy=localhost,127.0.0.1,::1',
              ),
            );
            if (mounted) notify('已复制 NAS 本机代理环境变量');
          },
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('虚拟网卡 TUN'),
          subtitle: Text(
            status['tunUnavailable'] ?? '权限可用。局域网、节点小宝和 root 服务直连。',
            style: context.fl.compact,
          ),
          onTap: networkEntry,
        ),
      ],
      if (Gateway.windows)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('开机自启'),
          subtitle: Text(
            '登录时打开 FlowLens。首次启用默认记住代理状态，可在下方单独关闭。',
            style: context.fl.compact,
          ),
          value: status['startup'] == true,
          onChanged: working
              ? null
              : (b) => command('/flowlens/startup', {'enabled': b}),
        ),
    ]),
    if (Gateway.windows) ...residentSettings(),
    heading('备份与维护'),
    box([
      if (kIsWeb)
        ListTile(
          leading: const Icon(Icons.folder_outlined),
          title: const Text('飞牛应用数据目录'),
          subtitle: SelectableText(status['dataDirectory'] ?? '由应用中心管理'),
        ),
      if (Gateway.windows && local != null && !local!.remote) ...[
        ListTile(
          leading: const Icon(Icons.folder_outlined),
          title: const Text('数据目录'),
          subtitle: Text(
            status['dataDirectory'] ?? '查看或更改配置、证书和存档的位置',
            style: context.fl.compact,
          ),
          onTap: () => Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) => DataDirectoryPage(gateway: local!),
            ),
          ),
        ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.admin_panel_settings_outlined),
          title: Text(status['portable'] == true ? 'TUN 临时授权' : 'TUN 系统服务'),
          subtitle: Text(
            status['portable'] == true
                ? '开启时申请管理员权限，关闭后释放网卡，不安装服务'
                : '查看服务状态，安装、修复或卸载服务',
            style: context.fl.compact,
          ),
          onTap: () => Navigator.push<void>(
            context,
            MaterialPageRoute(builder: (_) => TunServicePage(gateway: local!)),
          ),
        ),
        const Divider(),
      ],
      ListTile(
        leading: const Icon(Icons.dns_outlined),
        title: const Text('TUN 和地理数据库'),
        subtitle: Text('协议栈、MTU、排除网段、离线数据更新与回退', style: context.fl.compact),
        onTap: () => Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => NetworkOptionsPage(gateway: local!),
          ),
        ),
      ),
      const Divider(),
      ListTile(
        leading: const Icon(Icons.monitor_heart_outlined),
        title: const Text('日志与诊断报告'),
        subtitle: Text('查看最近的操作、清理日志或导出脱敏报告', style: context.fl.compact),
        onTap: () => Navigator.push<void>(
          context,
          MaterialPageRoute(
            builder: (_) => DiagnosticReportPage(gateway: local!),
          ),
        ),
      ),
      ListTile(
        leading: const Icon(Icons.system_update_alt),
        title: const Text('应用更新'),
        subtitle: Text(
          Gateway.harmony
              ? '打开发布页下载鸿蒙 HAP，真机安装需使用相同签名'
              : kIsWeb
              ? '查看发布说明和 FPK 构建方法，升级请在飞牛应用中心操作'
              : Gateway.linux
              ? '在浏览器中打开 GitHub 发布页，手动下载 Linux x64 包'
              : availableVersion.isEmpty
              ? '自动检查 GitHub Release、校验安装包'
              : '发现新版 $availableVersion，点击查看',
          style: context.fl.compact,
        ),
        onTap: openUpdatePage,
      ),
      ListTile(
        leading: const Icon(Icons.lock_outline),
        title: const Text('导出加密配置库'),
        subtitle: Text(
          '包含订阅、节点、规则、DNS 和历史版本，不含证书、流量与设备授权。',
          style: context.fl.compact,
        ),
        onTap: working ? null : () => backupLibrary(false),
      ),
      ListTile(
        leading: const Icon(Icons.restore),
        title: const Text('恢复加密备份'),
        subtitle: Text(
          running ? '请先停止代理' : '从 FlowLens 加密备份恢复到本机，也支持旧版备份。',
          style: context.fl.compact,
        ),
        onTap: running || working ? null : () => backupLibrary(true),
      ),
    ]),
    heading('调试与隐私'),
    box([
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('HTTPS 调试与证书'),
        subtitle: Text(
          '选择解密范围、检测或导出根证书，查看握手诊断与自动直通名单。',
          style: context.fl.compact,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => selectPage(httpsPage),
      ),
      if (local?.supportsMcp == true && !remote && status['mcp'] is bool) ...[
        divider,
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('MCP 客户端配置'),
          subtitle: Text('管理权限、查询调用历史，为客户端生成连接配置', style: context.fl.compact),
          trailing: const Icon(Icons.chevron_right),
          onTap: working ? null : openMcp,
        ),
      ],
    ]),
    Text(
      'FlowLens  ${status["version"] ?? ""}  ·  GPL-3.0    /    FlClash 0.9.5  ·  Sniffy 1.0.0',
      style: context.fl.compact,
    ),
  ]);
}
