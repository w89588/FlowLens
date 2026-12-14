part of 'main.dart';

class DataDirectoryPage extends StatefulWidget {
  const DataDirectoryPage({super.key, required this.gateway});
  final Gateway gateway;
  @override
  State<DataDirectoryPage> createState() => _DataDirectoryState();
}

class _DataDirectoryState extends State<DataDirectoryPage> {
  static const endpoint = '/flowlens/data-directory';
  final target = TextEditingController();
  Json? info;
  bool busy = false;
  String issue = '';

  @override
  void initState() {
    super.initState();
    if (!widget.gateway.remote) load();
  }

  @override
  void dispose() {
    target.dispose();
    super.dispose();
  }

  Future<void> load([String? action]) async {
    if (busy || widget.gateway.remote) return;
    setState(() {
      busy = true;
      issue = '';
    });
    try {
      final Json data = action == null
          ? await widget.gateway.read(endpoint)
          : await widget.gateway.post(endpoint, {
              'action': action,
              'path': target.text.trim(),
              'confirm': true,
            });
      if (!mounted) return;
      info = data;
      target.text = data['pending'] ?? '';
    } catch (e) {
      issue = e.toString().replaceFirst('Exception: ', '');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> choose() async {
    try {
      final folder = await Gateway.platform.invokeMethod<String>(
        'chooseDataDirectory',
      );
      if (mounted && folder != null) target.text = folder;
    } on PlatformException {
      if (mounted) setState(() => issue = '未能打开目录选择器，请输入完整路径。');
    }
  }

  Future<void> change(bool copy) async {
    final path = target.text.trim();
    if (path.isEmpty) {
      setState(() => issue = '请先指定目标文件夹。');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(copy ? '复制并切换数据目录？' : '使用这个目录中已有的数据？'),
        scrollable: true,
        content: Text(
          '$path\n\n'
          '${copy ? '下次启动时会把配置、证书私钥、插件和会话存档等复制到这个空目录。请使用仅自己可访问的文件夹。' : '下次启动时会读取该目录的配置、证书和插件，请确认来源可信。当前数据不会复制或合并。'}'
          '\n\n原目录保留。请先导出加密备份，再从托盘退出并重新打开 FlowLens。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('确认切换'),
          ),
        ],
      ),
    );
    if (mounted && ok == true) await load(copy ? 'copy' : 'use');
  }

  @override
  Widget build(BuildContext context) {
    final data = info;
    return Scaffold(
      appBar: AppBar(title: const Text('数据目录')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (widget.gateway.remote) const Text('只能在 Windows 本机管理数据目录。'),
          if (busy) const LinearProgressIndicator(),
          if (issue.isNotEmpty) ...[
            Text(issue, style: TextStyle(color: context.fl.danger)),
            if (data == null)
              TextButton(
                onPressed: busy ? null : () => load(),
                child: const Text('重新读取'),
              ),
            space,
          ],
          if (data != null) ...[
            box([
              const Text('当前目录', style: TextStyle(fontWeight: FontWeight.bold)),
              space,
              SelectableText(data['current']),
              space,
              Text(
                '配置、证书、插件、流量统计和已开启的会话存档保存在这里。最近 200 条操作日志只保留在内存中。',
                style: context.fl.compact,
              ),
              if (data['environment'] == true) ...[
                space,
                const Text('当前使用 FLOWLENS_DATA_DIR 指定的目录。修改或移除该环境变量后，请重新启动。'),
              ],
            ]),
            if (data['pending'] != null)
              box([
                Text(data['warning'] ?? '请从托盘退出后重新启动，新目录将在启动时生效。'),
                space,
                SelectableText(data['pending']),
                space,
                OutlinedButton(
                  onPressed: busy ? null : () => load('cancel'),
                  child: const Text('取消切换'),
                ),
              ]),
            if (data['environment'] != true)
              box([
                const Text(
                  '更改目录',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                space,
                TextField(
                  controller: target,
                  enabled: !busy,
                  decoration: InputDecoration(
                    labelText: '目标文件夹的完整路径',
                    suffixIcon: IconButton(
                      tooltip: '选择文件夹',
                      onPressed: busy ? null : choose,
                      icon: const Icon(Icons.folder_open_outlined),
                    ),
                  ),
                ),
                Wrap(
                  spacing: 12,
                  children: [
                    if (data['scoop'] != null)
                      TextButton(
                        onPressed: busy
                            ? null
                            : () => target.text = data['scoop'],
                        child: const Text('填入 Scoop 持久化目录'),
                      ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => target.text = data['default'],
                      child: const Text('填入 Windows 默认目录'),
                    ),
                  ],
                ),
                Text(
                  '复制时请选择空目录。若目录中已有 FlowLens 数据，可直接使用，两个目录不会合并。',
                  style: context.fl.compact,
                ),
                space,
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      onPressed: busy ? null : () => change(true),
                      child: const Text('复制到空目录并切换'),
                    ),
                    OutlinedButton(
                      onPressed: busy ? null : () => change(false),
                      child: const Text('使用已有数据'),
                    ),
                  ],
                ),
              ]),
          ],
        ],
      ),
    );
  }
}
