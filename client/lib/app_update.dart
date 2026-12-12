part of 'main.dart';

class AppUpdatePage extends StatefulWidget {
  const AppUpdatePage({super.key, required this.gateway});
  final Gateway gateway;
  @override
  State<AppUpdatePage> createState() => _AppUpdateState();
}

class _AppUpdateState extends State<AppUpdatePage> {
  Json status = {};
  Timer? poll;
  bool busy = false, polling = false;
  String issue = '', note = '';
  bool get windows => status['target'] == 'windows-x64';
  bool get android => status['target'] == 'android-arm64';
  String get stage => status['stage'] ?? 'idle';
  bool get working =>
      const {'checking', 'downloading', 'verifying'}.contains(stage);
  bool get ready => stage == 'ready';
  static const endpoint = '/procs/app-update';
  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void dispose() {
    poll?.cancel();
    super.dispose();
  }

  void schedule() {
    poll?.cancel();
    if (!mounted || !working && status['automatic'] != true) return;
    poll = Timer(Duration(seconds: working ? 1 : 30), refresh);
  }

  Future<void> refresh() async {
    if (widget.gateway.remote || busy || polling) return;
    polling = true;
    try {
      final Json data = await widget.gateway.read(endpoint);
      if (mounted && !busy) {
        setState(() {
          status = data;
          issue = '';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => issue = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      polling = false;
      if (issue.isEmpty) schedule();
    }
  }

  Future<bool> confirm(String title, String detail, String label) async {
    return await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            scrollable: true,
            title: Text(title),
            content: Text(detail),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(label),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> action(String name, {bool? useGH}) async {
    if (widget.gateway.remote || busy) return;
    final viaGH = useGH ?? status['viaGH'] == true;
    final file = status['name'] ?? '';
    final digest = status['sha256'];
    final prompt = switch (name) {
      'check' when viaGH => (
        '使用 GitHub CLI 检查？',
        '本次将运行本机的 gh，使用已有登录状态读取 w89588/FlowLens 最新正式发布。FlowLens 不读取或保存令牌。',
        '使用 gh 检查',
      ),
      'download' => (
        '下载并校验安装包？',
        '$file\n\n${viaGH ? '将运行本机 gh 下载私有发布。' : '将从 GitHub 下载安装包。'}下载完成后不会自动安装。',
        '确认下载',
      ),
      'page' => (
        '打开 GitHub 发布页？',
        '将在系统浏览器打开 github.com/w89588/FlowLens/releases/latest。如为私有仓库，请使用有访问权限的账号登录。',
        '打开浏览器',
      ),
      'folder' => (
        '打开下载目录？',
        '将打开系统文件管理器。未签名的安装包无法验证发布者身份，请仅在可信环境中使用。',
        '打开目录',
      ),
      'install' => (
        '调用系统安装程序？',
        '$file\n\n将再次验证 SHA-256，随后由系统提示安装。请先保存未提交的工作。${android ? '仅能覆盖安装包名和签名一致的版本。' : ''}',
        '继续安装',
      ),
      _ => null,
    };
    if (prompt != null && !await confirm(prompt.$1, prompt.$2, prompt.$3)) {
      return;
    }
    if (!mounted) return;
    poll?.cancel();
    setState(() {
      busy = true;
      issue = '';
      note = '';
    });
    try {
      if (android && name == 'page') {
        await Gateway.platform.invokeMethod<dynamic>('openReleasePage');
        return;
      }
      final Json data = await widget.gateway.post(endpoint, {
        'action': name,
        'viaGH': viaGH,
        'confirmed': true,
        if (digest != null &&
            const {'download', 'install', 'folder'}.contains(name))
          'sha256': digest,
      });
      if (!mounted) return;
      if (name == 'install' && android && data['path'] is String) {
        final result = await Gateway.platform.invokeMethod<dynamic>(
          'installUpdate',
          {'path': data['path']},
        );
        note = result is String ? result : '请在系统安装器中确认。';
      } else {
        status = data;
        if (name == 'install' && ready) note = '已打开安装程序，请按系统提示操作。';
      }
    } on PlatformException catch (e) {
      issue = e.message ?? '系统无法执行操作，请通过 GitHub 发布页手动更新。';
    } catch (e) {
      issue = e.toString().replaceFirst('Exception: ', '');
    } finally {
      if (mounted) setState(() => busy = false);
      schedule();
    }
  }

  String localTime(dynamic raw) {
    if (raw is! int || raw <= 0) return '尚未检查';
    return DateTime.fromMillisecondsSinceEpoch(raw)
        .toLocal()
        .toString()
        .substring(0, 16);
  }

  String mb(num n) => (n / 1048576).toStringAsFixed(1);
  @override
  Widget build(BuildContext context) {
    final num size = status['size'] ?? 0, received = status['received'] ?? 0;
    final name = '${status['name'] ?? ''}';
    final problem = issue.isEmpty ? status['message'] ?? '' : issue;
    final title = switch (stage) {
      'checking' => '正在检查更新',
      'published' || 'available' => '发现新版本 ${status['version']}',
      'latest' => '当前已是最新版本',
      'downloading' => '正在下载安装包',
      'verifying' => '正在重新校验',
      'ready' => '安装包已通过 SHA-256 校验',
      _ => '当前版本 ${status['current'] ?? '—'}',
    };
    return Scaffold(
      appBar: AppBar(title: const Text('检查更新')),
      body: SafeArea(
        child: widget.gateway.remote
            ? const Center(child: Text('仅可在本机检查和安装更新。'))
            : Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 30),
                    children: [
                      heading(
                        'FlowLens · ${windows
                            ? (status['portable'] == true ? 'Windows x64 便携版' : 'Windows x64')
                            : android
                            ? 'Android ARM64'
                            : '本机'}',
                      ),
                      box([
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: 18,
                            color: context.fl.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        space,
                        if (stage != 'idle')
                          Text(
                            '当前 ${status['current']} · ${status['viaGH'] == true ? '本机 GitHub CLI' : 'GitHub 公开接口'}',
                            style: context.fl.compact,
                          ),
                        if (name.isNotEmpty) ...[
                          space,
                          SelectableText(
                            '$name · ${mb(size)} MiB',
                            style: mono,
                          ),
                          space,
                          SelectableText(
                            'SHA-256\n${status['sha256']}',
                            style: mono.copyWith(
                              color: context.fl.muted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                        if (stage == 'downloading') ...[
                          space,
                          LinearProgressIndicator(
                            value: size > 0
                                ? (received / size).clamp(0, 1)
                                : null,
                          ),
                          space,
                          Text(
                            '${mb(received)} / ${mb(size)} MiB',
                            style: context.fl.compact,
                          ),
                        ] else if (busy || working) ...[
                          space,
                          const LinearProgressIndicator(),
                        ],
                        if (ready && windows) ...[
                          space,
                          Text(
                            status['portable'] == true
                                ? '已校验便携包。请退出 FlowLens，将 ZIP 解压到新目录后运行。'
                                : status['signed'] == true
                                ? 'Windows 已验证数字签名。'
                                : '此测试包没有数字签名。摘要仅用于核对发布文件，应用不会启动未签名的安装包。',
                            style: context.fl.compact,
                          ),
                        ],
                        if (android && name.endsWith('-test.apk')) ...[
                          space,
                          Text(
                            '这是测试签名版本。请确保签名与已装版本相同。',
                            style: context.fl.compact,
                          ),
                        ],
                        if (problem.isNotEmpty) ...[
                          space,
                          Text(
                            problem,
                            style: TextStyle(color: context.fl.danger),
                          ),
                        ],
                        if (note.isNotEmpty) ...[
                          space,
                          Text(
                            note,
                            style: TextStyle(color: context.fl.primary),
                          ),
                        ],
                        space,
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            if (stage == 'available')
                              FilledButton.icon(
                                onPressed: busy
                                    ? null
                                    : () => action('download'),
                                icon: const Icon(Icons.download_outlined),
                                label: const Text('下载并校验'),
                              ),
                            if (stage == 'downloading')
                              OutlinedButton(
                                onPressed: busy ? null : () => action('cancel'),
                                child: const Text('取消下载'),
                              ),
                            if (ready && (android || status['signed'] == true))
                              FilledButton(
                                onPressed: busy
                                    ? null
                                    : () => action('install'),
                                child: const Text('打开系统安装器'),
                              ),
                            if (ready && windows)
                              OutlinedButton(
                                onPressed: busy ? null : () => action('folder'),
                                child: const Text('打开下载目录'),
                              ),
                            if (status.isEmpty || issue.isNotEmpty)
                              TextButton(
                                onPressed: busy ? null : refresh,
                                child: const Text('刷新状态'),
                              ),
                          ],
                        ),
                      ]),
                      if (windows || android) ...[
                        heading('自动检查'),
                        box([
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('自动检查 GitHub Release'),
                            subtitle: Text(
                              '启动 20 秒后检查正式版，此后每 12 小时检查。连接失败后约 30 分钟重试。只提示，不自动下载或安装。',
                              style: context.fl.compact,
                            ),
                            value: status['automatic'] == true,
                            onChanged: working || busy
                                ? null
                                : (v) => action(
                                    v ? 'auto-on' : 'auto-off',
                                    useGH: false,
                                  ),
                          ),
                          Text(
                            '上次检查　${localTime(status['lastCheck'])}',
                            style: context.fl.compact,
                          ),
                          if (status['automatic'] == true &&
                              status['nextCheck'] != null &&
                              !ready)
                            Text(
                              '下次检查　${localTime(status['nextCheck'])}',
                              style: context.fl.compact,
                            ),
                        ]),
                      ],
                      heading('手动检查'),
                      box([
                        Text(
                          '自动检查仅访问 GitHub 公开接口，无需登录。手动使用 gh 时需单独确认。',
                          style: context.fl.compact,
                        ),
                        space,
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (windows || android)
                              FilledButton.icon(
                                onPressed: working || busy
                                    ? null
                                    : () => action('check', useGH: false),
                                icon: const Icon(Icons.refresh, size: 18),
                                label: const Text('检查公开版本'),
                              ),
                            if (windows)
                              OutlinedButton(
                                onPressed: working || busy
                                    ? null
                                    : () => action('check', useGH: true),
                                child: const Text('使用本机 gh'),
                              ),
                            if (status.isNotEmpty)
                              OutlinedButton.icon(
                                onPressed: busy ? null : () => action('page'),
                                icon: const Icon(Icons.open_in_new, size: 17),
                                label: const Text('GitHub 发布页'),
                              ),
                          ],
                        ),
                        space,
                        SelectableText(
                          'github.com/w89588/FlowLens/releases/latest',
                          style: context.fl.compact,
                        ),
                        if (android) ...[
                          space,
                          Text(
                            '从发布页手动下载时，选择 Android ARM64 的 APK。在浏览器的下载列表中点开文件，按系统提示确认。',
                            style: context.fl.compact,
                          ),
                        ],
                      ]),
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}
