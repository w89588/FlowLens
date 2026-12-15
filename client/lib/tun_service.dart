part of 'main.dart';

class TunServicePage extends StatefulWidget {
  const TunServicePage({super.key, required this.gateway});
  final Gateway gateway;

  @override
  State<TunServicePage> createState() => _TunServiceState();
}

class _TunServiceState extends State<TunServicePage> {
  static const path = '/flowlens/tun-service';
  Json? service;
  bool active = false, occupied = false, loading = false;
  String issue = '', progress = '';

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh({String? action, String? label}) async {
    final g = widget.gateway;
    if (g.remote || loading) return;
    setState(() {
      loading = true;
      issue = '';
      progress = action == null ? '正在检查服务和运行文件…' : '等待 Windows 管理员授权和操作结果…';
    });
    String error = '';
    if (action != null) {
      try {
        await g.post(path, {'action': action, 'confirm': true});
      } catch (e) {
        error = '$e'.replaceFirst('Exception: ', '');
      }
    }
    if (!mounted) return;
    // An elevation prompt can be cancelled, or the service can change while
    // it is displayed. Always re-read the local state after an action.
    try {
      final Json data = await g.read(path);
      if (!mounted) return;
      service = data['service'] as Json;
      active = data['tun'] == true;
      occupied = data['busy'] == true;
      if (label != null && error.isEmpty) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$label完成')));
      }
    } catch (_) {
      service = null;
      error = [if (error.isNotEmpty) error, '无法读取服务状态，请刷新重试。'].join('\n');
    } finally {
      if (mounted) {
        setState(() {
          loading = false;
          progress = '';
          issue = error;
        });
      }
    }
  }

  Future<void> confirm(String action, String label) async {
    if (loading || widget.gateway.remote) return;
    final message = switch (action) {
      'uninstall' =>
        '将停止并移除系统服务，保留运行文件和配置。之后可在这里重新安装。未安装服务时，启用 TUN 需要以管理员身份启动 FlowLens。',
      'repair' => '将重启服务、恢复自动启动，并重新绑定到完成管理员授权的 Windows 账户。其他账户将无法使用该服务。',
      _ => '服务将随 Windows 自动启动，只为完成管理员授权的账户提供虚拟网卡。安装后仍需在主窗口手动开启 TUN。',
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$label？'),
        content: Text('$message\n\nWindows 可能会请求管理员授权。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认'),
          ),
        ],
      ),
    );
    if (mounted && ok == true) await refresh(action: action, label: label);
  }

  @override
  Widget build(BuildContext context) {
    final s = service;
    final portable = s?['portable'] == true;
    final installed = s?['installed'] == true;
    final manageable = s?['manageable'] == true;
    final ready = s?['running'] == true && s?['authorized'] == true;
    final blocked = loading || active || occupied || !manageable;
    final status = portable
        ? (active ? 'TUN 运行中' : '按需授权')
        : !installed
        ? (manageable ? '未安装' : '暂不可用')
        : s?['running'] != true
        ? '已停止'
        : ready
        ? '运行中'
        : '当前账户未授权';
    return Scaffold(
      appBar: AppBar(
        title: Text(portable ? 'TUN 临时授权' : 'TUN 系统服务'),
        actions: [
          if (!widget.gateway.remote)
            IconButton(
              tooltip: '刷新服务状态',
              onPressed: loading ? null : () => refresh(),
              icon: const Icon(Icons.refresh),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (widget.gateway.remote)
            const Text('请在 Windows 本机管理 TUN 服务。')
          else ...[
            if (loading) ...[
              const LinearProgressIndicator(),
              space,
              Text(progress, style: context.fl.compact),
              space,
            ],
            if (issue.isNotEmpty) ...[
              Text(issue, style: TextStyle(color: context.fl.danger)),
              space,
            ],
            if (s != null)
              box([
                Row(
                  children: [
                    Icon(
                      Icons.shield_outlined,
                      color: ready ? context.fl.primary : context.fl.secondary,
                    ),
                    gap,
                    Expanded(
                      child: Text(
                        status,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 18,
                        ),
                      ),
                    ),
                  ],
                ),
                space,
                Text(s['message'] ?? ''),
                if (!portable && (active || occupied)) ...[
                  space,
                  Text(
                    active
                        ? 'TUN 正在使用。请先在主窗口关闭 TUN，再刷新本页。'
                        : '已有服务操作正在进行，请稍后刷新。',
                    style: TextStyle(color: context.fl.secondary),
                  ),
                ],
                if (manageable) ...[
                  space,
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      if (!installed)
                        FilledButton(
                          onPressed: blocked
                              ? null
                              : () => confirm('install', '安装服务'),
                          child: const Text('安装服务'),
                        )
                      else ...[
                        FilledButton(
                          onPressed: blocked
                              ? null
                              : () => confirm('repair', '修复服务'),
                          child: const Text('修复服务'),
                        ),
                        OutlinedButton(
                          onPressed: blocked
                              ? null
                              : () => confirm('uninstall', '卸载服务'),
                          child: const Text('卸载服务'),
                        ),
                      ],
                    ],
                  ),
                ],
              ]),
            if (portable)
              box([
                const Text(
                  '如何开启 TUN？',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                space,
                const Text(
                  '在主窗口的网络入口勾选「虚拟网卡 TUN」，确认 Windows 管理员授权。取消授权会保留当前代理。',
                ),
                space,
                Text(
                  '关闭 TUN 或退出 FlowLens 后，临时进程会退出。启用「记住代理运行状态」且退出前 TUN 仍在运行时，下次启动会申请一次授权。取消后可点「重试」。',
                  style: context.fl.compact,
                ),
              ])
            else
              box([
                const Text(
                  '何时需要这个服务？',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                space,
                const Text('希望日常以普通权限开启 TUN 时，可以安装此服务。只用系统代理或手动代理时无需安装。'),
                space,
                Text(
                  '安装版的内核和服务文件位于系统 Program Files 下的 FlowLens Runtime 目录。服务只负责创建虚拟网卡。管理服务不会自动切换网络入口。',
                  style: context.fl.compact,
                ),
              ]),
          ],
        ],
      ),
    );
  }
}
