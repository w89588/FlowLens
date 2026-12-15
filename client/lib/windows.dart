part of 'main.dart';

// A second desktop UI process owns its own Flutter runtime. It attaches to
// the already running core via an inherited pipe, never starting another one.
class _CaptureWindow {
  Process? child;
  Gateway? source;
  bool opening = false;
  int generation = 0;

  Future<void> close() async {
    generation++;
    final process = child;
    source = null;
    if (process == null) return;
    try {
      await process.stdin.close();
    } on IOException {
      // The user may have already closed this window.
    }
    await process.exitCode;
  }

  Future<void> open(Gateway local, Gateway? device) async {
    if (opening) return;
    opening = true;
    try {
      final current = child;
      if (current != null) {
        if (identical(source, device ?? local)) {
          try {
            current.stdin.writeln('focus');
            await current.stdin.flush();
            return;
          } on IOException {
            // The previous window has just been closed.
          }
        }
        await close();
      }
      final request = ++generation;
      final process = await Process.start(Platform.resolvedExecutable, [
        '--capture',
      ], workingDirectory: File(Platform.resolvedExecutable).parent.path);
      unawaited(process.stdout.drain<void>());
      unawaited(process.stderr.drain<void>());
      if (request != generation) {
        await process.stdin.close();
        return;
      }
      child = process;
      source = device ?? local;
      unawaited(
        process.exitCode.then((_) {
          if (child == process) {
            child = null;
            source = null;
          }
        }),
      );
      unawaited(process.stdin.done.catchError((Object _) {}));
      process.stdin.writeln(
        jsonEncode({
          'base': local.base.toString(),
          'token': local.token,
          if (device != null)
            'remote': {
              'base': device.base.toString(),
              'token': device.token,
              'sha256': device.pin,
              if (!device.legacyPeer) 'api': 'flowlens',
            },
        }),
      );
      await process.stdin.flush();
    } finally {
      opening = false;
    }
  }
}

extension _WindowControls on _Desk {
  Future<void> openCapture() async {
    if (!mounted || local == null || widget.captureOnly) return;
    if (!kIsWeb && Gateway.desktop && widget.gateway == null) {
      try {
        await captureWindow.open(local!, device);
      } catch (_) {
        notify('无法打开抓包窗口，请重试。');
      }
    } else {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) =>
              Workbench(captureOnly: true, gateway: local, paired: device),
        ),
      );
      if (mounted) await refresh(force: true);
    }
  }

  Future<void> attachCapture() async {
    final attached = Completer<String>();
    void disconnected() {
      unawaited(Gateway.platform.invokeMethod<void>('closeWindow'));
    }

    parentMessages = stdin
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (!attached.isCompleted) {
              attached.complete(line);
            } else if (line == 'focus') {
              unawaited(Gateway.platform.invokeMethod<void>('focusWindow'));
            }
          },
          onDone: disconnected,
          onError: (Object _) => disconnected(),
          cancelOnError: true,
        );
    final Json info = jsonDecode(
      await attached.future.timeout(const Duration(seconds: 8)),
    );
    final uri = Uri.parse(info['base']);
    if (uri.scheme != 'http' ||
        uri.host != '127.0.0.1' ||
        !uri.hasPort ||
        uri.userInfo.isNotEmpty) {
      throw const FormatException('抓包窗口无法连接到本机内核');
    }
    if (info['remote'] != null) {
      device = Gateway.paired(jsonEncode(info['remote']));
    }
    local = Gateway(uri, info['token']);
  }

  Future<void> startStop() => perform(() async {
    if (running && Gateway.mobileHost && status['tun'] == true) {
      await Gateway.platform.invokeMethod('vpn', false);
    }
    await api.post(running ? '/flowlens/stop' : '/flowlens/start', {
      'port': port,
    });
  });

  bool entryActive(String name) => name == 'manual'
      ? status['system'] != true && status['tun'] != true
      : status[name] == true;

  Map<String, bool> get entryChoices => {
    for (final name in ['manual', 'system', 'tun']) name: entryActive(name),
  };

  String get entryLabel =>
      switch ((entryActive('system'), entryActive('tun'))) {
        (true, true) => '系统代理 + TUN',
        (true, false) => '系统代理',
        (false, true) => 'TUN',
        _ => '手动代理',
      };

  Future<void> networkEntry() async {
    if (remote || working) return;
    final selected = entryChoices;
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('网络入口'),
        children: [
          for (final option in [
            ('manual', '仅代理端口', '关闭网络接管，保留 HTTP / SOCKS 端口和局域网设置。'),
            if (Gateway.windows)
              ('system', '系统代理', '让使用 Windows 系统代理的应用通过 FlowLens 连接。'),
            (
              'tun',
              '虚拟网卡 TUN',
              Gateway.windows
                  ? status['portable'] == true
                        ? '开启时 Windows 会请求管理员授权，关闭后释放网卡，无需安装服务。'
                        : '按路由接管 TCP 和 UDP。需要 TUN 系统服务或管理员权限。'
                  : kIsWeb
                  ? '绕过局域网、节点小宝及 root 服务，保留 NAS 管理连接。'
                  : Gateway.linux
                  ? '需要 /dev/net/tun 和内核的 CAP_NET_ADMIN 权限。'
                  : '使用系统 VPN，需在手机上确认授权。',
            ),
          ])
            ListTile(
              leading: Icon(
                selected[option.$1]!
                    ? Icons.check_box
                    : Icons.check_box_outline_blank,
                color: context.fl.primary,
              ),
              title: Text(option.$2),
              subtitle: Text(option.$3, style: context.fl.compact),
              onTap: () => Navigator.pop(c, option.$1),
            ),
          if (Gateway.windows)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
              child: Text(
                '系统代理和 TUN 可同时开启。应用绕过系统代理时，连接仍可能经过 TUN。',
                style: context.fl.compact,
              ),
            ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    await changeEntry(choice, !selected[choice]!);
  }

  Future<void> changeEntry(String choice, bool enabled) async {
    if (!mounted || remote || working || entryActive(choice) == enabled) return;
    if (kIsWeb && choice == 'tun' && enabled) {
      if (status['tunUnavailable'] != null) {
        notify(status['tunUnavailable']);
        return;
      }
      if (!await confirm(
            '开启 NAS TUN',
            '这会改变 NAS 路由，可能中断当前连接。请先确认已排除管理网段并可从本机恢复。',
            '继续',
          ) ||
          !mounted) {
        return;
      }
    }
    if (choice == 'manual' && !enabled) return;
    if (!running && enabled && choice != 'manual') {
      if (!await confirm(
            '先启动代理？',
            '将启动端口 $port 并开启${choice == 'tun' ? ' TUN' : '系统代理'}。',
            '启动并开启',
          ) ||
          !mounted ||
          remote ||
          working) {
        return;
      }
      if (!running) await startStop();
      if (!mounted || remote || !running || entryActive(choice)) return;
    }
    if (Gateway.mobileHost) {
      await toggleVPN(choice == 'tun' && enabled);
    } else if (choice == 'manual') {
      await command('/flowlens/entry', {'mode': 'manual'});
    } else {
      await command('/flowlens/$choice', {'enabled': enabled});
    }
  }

  Widget header({List<Widget> actions = const []}) {
    final cap = status['capture']?['profileId'] != null
        ? '应用抓包'
        : {'off': '未抓包', 'all': '全局抓包', 'scope': '指定抓包'}[capture] ?? '未抓包';
    final entry = entryLabel;
    final only = widget.captureOnly;
    return Container(
      height: mobile ? 62 : 72,
      padding: EdgeInsets.symmetric(horizontal: mobile ? 6 : 18),
      color: context.fl.nav,
      child: LayoutBuilder(
        builder: (context, box) {
          final textFactor = MediaQuery.textScalerOf(context).scale(14) / 14;
          final available =
              (box.maxWidth - 48 * actions.length) / textFactor.clamp(1, 2);
          final dense = available < 610;
          final compactSection =
              dense &&
              (actions.isNotEmpty ||
                  entryActive('system') && entryActive('tun'));
          return Row(
            children: [
              if (only && ModalRoute.of(context)?.isFirst == false)
                IconButton(
                  tooltip: '返回主窗口',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.arrow_back),
                ),
              if (mobile)
                IconButton(
                  tooltip: only ? '抓包工具' : '打开导航',
                  onPressed: () => scaffold.currentState?.openDrawer(),
                  icon: const Icon(Icons.menu),
                ),
              if (compactSection)
                Expanded(
                  child: Text(
                    pages[page],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                )
              else if (!dense || only && available >= 450)
                Text(
                  pages[page],
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              if (!remote && available > 820) ...[
                const SizedBox(width: 24),
                Icon(
                  Icons.circle,
                  size: 8,
                  color: running ? context.fl.primary : context.fl.muted,
                ),
                const SizedBox(width: 7),
                Text(
                  running ? '127.0.0.1:${status['port']}' : '代理未启动',
                  style: context.fl.compact,
                ),
                if (available > 1070) ...[
                  gap,
                  Text(
                    '↑ ${rate(status['upload'])}    ↓ ${rate(status['download'])}',
                    style: context.fl.compact,
                  ),
                ],
              ],
              if (!compactSection) const Spacer(),
              ...actions,
              if (!only && !remote && available >= 660)
                IconButton(
                  tooltip: '快捷操作 · Ctrl + K',
                  onPressed: working ? null : () => quickActions(),
                  icon: Icon(Icons.bolt_outlined, color: context.fl.primary),
                ),
              if (remote) ...[
                if (only)
                  Text('远程手机', style: context.fl.compact)
                else ...[
                  IconButton(
                    tooltip: '打开抓包工作台',
                    onPressed: openCapture,
                    icon: const Icon(Icons.open_in_new),
                  ),
                  TextButton.icon(
                    onPressed: disconnect,
                    icon: const Icon(Icons.smartphone),
                    label: const Text('切回本机'),
                  ),
                ],
              ] else if (compactSection) ...[
                if (available >= 350 || actions.isEmpty)
                  IconButton(
                    tooltip: only ? cap : entry,
                    onPressed: working
                        ? null
                        : only
                        ? captureMode
                        : networkEntry,
                    icon: Icon(only ? Icons.radar_rounded : Icons.lan_outlined),
                  ),
                if (box.maxWidth >= 340)
                  IconButton(
                    tooltip: running ? '停止代理' : '启动代理',
                    onPressed: working ? null : startStop,
                    icon: Icon(
                      running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                      color: context.fl.primary,
                    ),
                  ),
              ] else ...[
                if (!only)
                  TextButton.icon(
                    onPressed: working ? null : networkEntry,
                    icon: Icon(
                      Icons.lan_outlined,
                      size: 18,
                      color: entry == '手动代理'
                          ? context.fl.muted
                          : context.fl.primary,
                    ),
                    label: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(entry),
                        const Icon(Icons.expand_more, size: 16),
                      ],
                    ),
                  ),
                if (!dense) gap,
                if (only || !dense)
                  TextButton.icon(
                    onPressed: only ? captureMode : openCapture,
                    icon: Icon(
                      only ? Icons.fiber_manual_record : Icons.open_in_new,
                      size: only ? 13 : 17,
                      color: capture == 'off'
                          ? context.fl.muted
                          : context.fl.danger,
                    ),
                    label: Text(only ? cap : '抓包窗口'),
                  ),
                if (!only && dense)
                  IconButton(
                    tooltip: '打开抓包工作台',
                    onPressed: openCapture,
                    icon: Icon(
                      Icons.open_in_new,
                      size: 19,
                      color: capture == 'off'
                          ? context.fl.muted
                          : context.fl.danger,
                    ),
                  ),
                if (!dense) gap,
                if (available < 340)
                  IconButton(
                    tooltip: running ? '停止代理' : '启动代理',
                    onPressed: working ? null : startStop,
                    icon: Icon(
                      running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                      color: context.fl.primary,
                    ),
                  )
                else
                  FilledButton.icon(
                    onPressed: working ? null : startStop,
                    icon: Icon(
                      running ? Icons.stop_rounded : Icons.play_arrow_rounded,
                      size: 19,
                    ),
                    label: Text(running ? '停止' : '启动'),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}
