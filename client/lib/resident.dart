part of 'main.dart';

class _Resident {
  bool active = false, quitting = false, restarting = false, menuOpen = false;
  bool shortcut = false;
  bool? hide;
  Timer? wake;
  final List<DateTime> failures = [];
  String? unavailable;
}

// Action IDs are valid for a single menu. All network commands and controller
// credentials stay in Dart and the local kernel process.
class _TrayActions {
  final List<Future<void> Function()> handlers = [];
  List<Object> item(
    String label,
    Future<void> Function() action, {
    bool checked = false,
  }) {
    handlers.add(action);
    return [clean(label), handlers.length, checked];
  }

  String clean(String label) =>
      label.replaceAll('&', '&&').replaceAll(RegExp('[\\t\\r\\n]'), ' ');
  List<Object> group(String name, List<List<Object>> entries) => [
    clean(name),
    0,
    false,
    entries,
  ];
  Future<void> selected(int? id) async {
    if (id != null && id > 0 && id <= handlers.length) await handlers[id - 1]();
  }
}

extension _ResidentControls on _Desk {
  Json get residentInfo =>
      status['resident'] is Json ? status['resident'] : <String, dynamic>{};
  void initResident() {
    if (!Platform.isWindows ||
        widget.captureOnly ||
        widget.gateway != null ||
        !mounted) {
      return;
    }
    resident.active = true;
    Gateway.platform.setMethodCallHandler((call) async {
      if (!mounted) return;
      switch (call.method) {
        case 'quickShortcut':
          await quickActions();
        case 'residentClose':
          await _exitResident();
        case 'residentMenu':
          await _residentMenu();
        case 'residentWake':
          resident.wake?.cancel();
          resident.wake = Timer(const Duration(seconds: 2), _residentWake);
      }
    });
    _watchWorker(local!);
    syncResident();
  }

  void disposeResident() {
    if (!resident.active) return;
    resident.active = false;
    resident.quitting = true;
    resident.wake?.cancel();
    Gateway.platform.setMethodCallHandler(null);
  }

  void syncResident() {
    if (!resident.active || !mounted || remote) return;
    final hide = residentInfo['hide'] == true;
    if (resident.hide == hide) return;
    resident.hide = hide;
    unawaited(_configureTray(hide));
  }

  Future<void> _configureTray(bool hide) async {
    try {
      final available = await Gateway.platform.invokeMethod<bool>(
        'residentInit',
        hide,
      );
      if (available != true) throw StateError('tray unavailable');
      if (mounted && resident.unavailable != null) {
        update(() => resident.unavailable = null);
      }
    } catch (_) {
      if (mounted) update(() => resident.unavailable = '系统托盘不可用，关闭窗口时将退出程序。');
    }
  }

  Future<void> _residentWake() async {
    final gateway = local;
    if (!mounted ||
        resident.quitting ||
        resident.restarting ||
        gateway == null) {
      return;
    }
    try {
      await gateway.post('/flowlens/resident', {'action': 'wake'});
    } catch (_) {
      // The status poll reports pending recovery and port conflicts.
    }
    if (mounted && local == gateway) await refresh(force: true);
  }

  void _watchWorker(Gateway gateway) {
    final proc = gateway.worker;
    if (proc == null) return;
    unawaited(
      proc.exitCode.then((_) async {
        if (!mounted ||
            !resident.active ||
            resident.quitting ||
            gateway != local) {
          return;
        }
        await _restartResident(gateway);
      }),
    );
  }

  Future<void> _restartResident(Gateway previous) async {
    if (resident.restarting) return;
    resident.restarting = true;
    final reopen = captureWindow.child != null;
    final failures = resident.failures;
    final now = DateTime.now();
    failures.removeWhere((n) => now.difference(n) > const Duration(minutes: 1));
    timer?.cancel();
    generation++;
    previous.client.close(force: true);
    try {
      await captureWindow.close().timeout(const Duration(seconds: 3));
    } catch (_) {}
    if (!mounted || resident.quitting) return;
    update(() {
      error = '代理内核意外退出，正在重新连接。';
      if (!remote) status = {};
      nodes = {};
      speeds.clear();
    });
    while (failures.length < 3) {
      failures.add(DateTime.now());
      await Future<void>.delayed(Duration(seconds: failures.length));
      if (!mounted || resident.quitting) return;
      Gateway next;
      try {
        next = await Gateway.start();
      } catch (_) {
        continue;
      }
      if (!mounted || resident.quitting) {
        next.close();
        return;
      }
      resident.restarting = false;
      generation++;
      local = next;
      _watchWorker(next);
      timer = Timer.periodic(
        const Duration(milliseconds: 1500),
        (_) => refresh(),
      );
      await refresh(force: true);
      if (!mounted || next != local || resident.quitting) return;
      notify('代理内核已重新连接。请检查网络入口，抓包保持关闭。');
      if (reopen) await openCapture();
      return;
    }
    resident.restarting = false;
    if (!mounted) return;
    await _showResident();
    update(() {
      local = null;
      error = '代理内核在一分钟内多次退出，已暂停自动重启。请检查安装和端口后重新连接。';
    });
  }

  Future<void> _showResident() =>
      Gateway.platform.invokeMethod<void>('focusWindow');
  Future<void> _exitResident() async {
    if (resident.quitting) return;
    resident.quitting = true;
    try {
      if (!resident.restarting && local != null) {
        await local!.post('/flowlens/resident', {'action': 'quit'});
      }
      try {
        await captureWindow.close().timeout(const Duration(seconds: 3));
      } catch (_) {}
      await Gateway.platform.invokeMethod<void>('closeWindow');
    } catch (e) {
      resident.quitting = false;
      await _showResident();
      if (!mounted) return;
      notify('尚未退出，网络入口未确认释放。${e.toString().replaceFirst('Exception: ', '')}');
      await refresh(force: true);
    }
  }

  Future<void> _residentMenu() async {
    if (resident.menuOpen || resident.quitting) return;
    resident.menuOpen = true;
    try {
      final menu = _TrayActions();
      final entries = <List<Object>>[menu.item('显示 FlowLens', _showResident)];
      if (local != null && !resident.restarting && !remote) {
        entries.add(
          menu.item('快捷操作中心', () async {
            await _showResident();
            if (mounted) await quickActions();
          }),
        );
        entries.add(menu.item('打开抓包窗口', openCapture));
        entries.add([]);
        entries.add(menu.item(running ? '停止代理' : '启动代理', startStop));
        final selected = entryChoices;
        entries.add(
          menu.group('网络入口', [
            for (final pair in [
              ('manual', '手动代理'),
              ('system', '系统代理'),
              ('tun', '虚拟网卡 TUN'),
            ])
              menu.item(pair.$2, () async {
                if (!running && pair.$1 != 'manual') await _showResident();
                if (!mounted || remote || working) return;
                await changeEntry(pair.$1, !selected[pair.$1]!);
              }, checked: selected[pair.$1]!),
          ]),
        );
        entries.add(
          menu.group('分流模式', [
            for (final pair in [
              ('rule', '规则'),
              ('global', '全局代理'),
              ('direct', '全部直连'),
            ])
              menu.item(pair.$2, () async {
                await command('/flowlens/mode', {'mode': pair.$1});
                if (!mounted || remote || mihomoDraft.dirty) return;
                if (page == 2) {
                  final Json data = await local!.read('/flowlens/config');
                  if (mounted && !mihomoDraft.dirty) {
                    update(() => mihomoDraft.replace(data));
                  }
                }
              }, checked: status['mode']?.toString().toLowerCase() == pair.$1),
          ]),
        );
        try {
          final Json library = await local!
              .read('/flowlens/library')
              .timeout(const Duration(milliseconds: 800));
          final profiles = <List<Object>>[
            for (final item in _maps(library['entries']))
              menu.item(item['name'], () async {
                await _showResident();
                if (mounted) await quickLibrary(library, item);
              }, checked: item['id'] == library['active']),
          ];
          if (profiles.isNotEmpty) entries.add(menu.group('切换配置', profiles));
        } catch (_) {}
        Json currentNodes = {};
        try {
          currentNodes = await local!
              .read('/flowlens/nodes')
              .timeout(const Duration(milliseconds: 800));
        } catch (_) {}
        final groups = <List<Object>>[];
        for (final entry in currentNodes.entries) {
          final g = entry.value;
          if (g is! Map ||
              g['all'] is! List ||
              g['type']?.toString().toLowerCase() != 'selector') {
            continue;
          }
          final members = (g['all'] as List).whereType<String>().toList();
          final choices = <List<Object>>[];
          for (final name in members) {
            choices.add(
              menu.item(
                name,
                () => command('/flowlens/select', {
                  'group': entry.key,
                  'name': name,
                  'revision': g['revision'],
                }),
                checked: g['now'] == name,
              ),
            );
          }
          if (choices.isEmpty) continue;
          groups.add(
            menu.group(
              entry.key,
              choices.length <= 30
                  ? choices
                  : [
                      for (int start = 0; start < choices.length; start += 30)
                        menu.group(
                          '${start + 1} – ${(start + 30).clamp(0, choices.length)}',
                          choices.skip(start).take(30).toList(),
                        ),
                    ],
            ),
          );
        }
        if (groups.isNotEmpty) entries.add(menu.group('代理节点', groups));
      }
      entries.add([]);
      entries.add(menu.item('退出 FlowLens', _exitResident));
      if (!mounted) return;
      final id = await Gateway.platform.invokeMethod<int>(
        'residentShowMenu',
        entries,
      );
      if (mounted && !resident.quitting) await menu.selected(id);
    } catch (_) {
      if (mounted) await _showResident();
    } finally {
      resident.menuOpen = false;
    }
  }

  Future<void> _setResident(Json data) => command('/flowlens/resident', data);

  List<Widget> residentSettings() => [
    heading('Windows 常驻与恢复'),
    box([
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: resident.shortcut,
        onChanged: resident.active ? setGlobalShortcut : null,
        title: const Text('全局快捷键 Ctrl + Alt + K'),
        subtitle: Text(
          '仅本次运行有效，最小化时也能打开快捷操作。主窗口内可用 Ctrl + K 搜索、Ctrl + Shift + P 启停代理。',
          style: context.fl.compact,
        ),
      ),
    ]),
    box([
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('关闭窗口时最小化到托盘'),
        subtitle: Text(
          resident.unavailable ?? '左键托盘图标打开主窗口，右键切换节点、模式和入口，或退出程序。',
          style: context.fl.compact,
        ),
        value: residentInfo['hide'] == true,
        onChanged: working
            ? null
            : (v) => _setResident({'action': 'settings', 'hide': v}),
      ),
      divider,
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('记住代理运行状态'),
        subtitle: Text(
          status['portable'] == true
              ? '恢复上次运行的代理、端口和网络入口。便携版恢复 TUN 时会申请管理员授权。'
              : '恢复上次运行状态、端口和入口。手动停止后保持停止。局域网沿用已保存的开关，抓包和 HTTPS 解密不自动恢复。',
          style: context.fl.compact,
        ),
        value: residentInfo['remember'] == true,
        onChanged: working
            ? null
            : (v) async {
                if (v &&
                    !await confirm(
                      '允许自动恢复网络入口？',
                      status['portable'] == true
                          ? '将恢复上次开启的网络入口。便携版恢复 TUN 时，请确认 Windows 管理员授权。手动停止后，下次仍保持停止。Windows 代理设置变化时不会自动接管。'
                          : '以后打开 FlowLens、登录自启或内核重启时，将恢复本机代理、系统代理和 TUN 各自的运行状态。手动停止后，下次仍保持停止。Windows 代理设置变化时不会自动接管。',
                      '允许恢复',
                    )) {
                  return;
                }
                if (mounted && !remote) {
                  await _setResident({
                    'action': 'settings',
                    'remember': v,
                    'confirm': v,
                  });
                }
              },
      ),
    ]),
  ];

  Widget residentBanner() {
    if (remote) return const SizedBox.shrink();
    final info = residentInfo;
    final recovery = info['recovery']?.toString() ?? '';
    final message = recovery.isNotEmpty
        ? recovery
        : info['message']?.toString() ?? '';
    if (message.isEmpty) return const SizedBox.shrink();
    final portIssue = info['portConflict'] == true && recovery.isEmpty;
    final retry = recovery.isNotEmpty || info['retry'] == true;
    return Material(
      color: context.fl.dangerFill,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                message,
                style: const TextStyle(fontSize: 13),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (portIssue)
              TextButton(
                onPressed: working
                    ? null
                    : () async {
                        if (!await confirm(
                          '更换监听端口？',
                          '自动查找可同时监听 TCP 与 UDP 的空闲端口并保存，按当前局域网设置启动手动代理。请同步更新测试应用里的代理地址。',
                          '换端口并启动',
                        )) {
                          return;
                        }
                        if (mounted && !remote) {
                          await _setResident({
                            'action': 'freePort',
                            'confirm': true,
                          });
                        }
                      },
                child: const Text('更换端口'),
              )
            else if (retry)
              TextButton(
                onPressed: working
                    ? null
                    : () => _setResident({'action': 'retry'}),
                child: const Text('重试'),
              )
            else
              IconButton(
                tooltip: '知道了',
                onPressed: () => _setResident({'action': 'dismiss'}),
                icon: const Icon(Icons.close, size: 19),
              ),
          ],
        ),
      ),
    );
  }
}
