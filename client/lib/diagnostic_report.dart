part of 'main.dart';

class DiagnosticReportPage extends StatefulWidget {
  const DiagnosticReportPage({super.key, required this.gateway});
  final Gateway gateway;
  @override
  State<DiagnosticReportPage> createState() => _DiagnosticReportPageState();
}

class _DiagnosticReportPageState extends State<DiagnosticReportPage> {
  Json? report;
  String issue = '';
  bool busy = false, onlyFailed = false;

  @override
  void initState() {
    super.initState();
    fetch();
  }

  String stamp(int ms) =>
      DateTime.fromMillisecondsSinceEpoch(ms).toString().split('.').first;

  Future<void> fetch({bool clear = false}) async {
    if (busy || !mounted) return;
    setState(() {
      busy = true;
      issue = '';
    });
    try {
      final Json raw = await widget.gateway.read(
        '/flowlens/report',
        method: clear ? 'POST' : 'GET',
        body: clear ? {'action': 'clear'} : null,
      );
      // Explicitly project the exported schema even when connected to a newer core.
      final events = (raw['events'] as List).cast<Json>();
      final safe = <String, dynamic>{
        'version': raw['version'] as String,
        'os': raw['os'] as String,
        'architecture': raw['architecture'] as String,
        'running': raw['running'] as bool,
        'generatedAt': raw['generatedAt'] as int,
        'events': <Json>[
          for (final e in events)
            {
              'at': e['at'] as int,
              'action': e['action'] as String,
              'success': e['success'] as bool,
            },
        ],
      };
      if (mounted) setState(() => report = safe);
    } catch (_) {
      if (mounted) {
        setState(() {
          report = null;
          issue = '无法读取诊断报告，请稍后重试。';
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> exportReport() async {
    if (busy || report == null) return;
    final snapshot = report!;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('导出诊断报告？'),
        content: Text(
          '包含本页的运行状态、版本、系统架构和全部 ${snapshot['events'].length} 条操作记录（含时间与结果）。文件仅保存到本地，不会上传。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('保存 JSON'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    setState(() => busy = true);
    try {
      final name =
          'FlowLens-report-${DateTime.now().millisecondsSinceEpoch}.json';
      final path = await widget.gateway.saveDownload(
        name,
        Uint8List.fromList(utf8.encode(pretty.convert(snapshot))),
      );
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('已保存至 $path')));
      }
    } catch (_) {
      if (mounted) setState(() => issue = '未能保存报告，请检查保存位置。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> clearLog() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('清空操作日志？'),
        content: const Text('清空本次运行中的所有操作记录。已导出的文件和本地会话历史会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (mounted && ok == true) await fetch(clear: true);
  }

  @override
  Widget build(BuildContext context) {
    final data = report;
    final list = (data?['events'] as List? ?? []).cast<Json>();
    final rows = onlyFailed
        ? list.where((e) => e['success'] == false).toList()
        : list;
    return Scaffold(
      appBar: AppBar(
        title: const Text('诊断与操作日志'),
        actions: [
          IconButton(
            onPressed: busy ? null : () => fetch(),
            tooltip: '刷新报告',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 880),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (busy) const LinearProgressIndicator(),
                if (issue.isNotEmpty)
                  Text(issue, style: TextStyle(color: context.fl.danger)),
                if (data != null) ...[
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: context.fl.surface,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          'FlowLens ${data['version']}  ·  ${data['os']} / ${data['architecture']}',
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        space,
                        Text(
                          '代理${data['running'] ? '运行中' : '已停止'}    ${stamp(data['generatedAt'])}',
                          style: context.fl.compact,
                        ),
                        space,
                        Text(
                          '仅保留最近 200 条操作的名称、时间和结果，退出内核即清空。不包含流量、配置内容、凭据和设备标识。',
                          style: context.fl.compact,
                        ),
                        space,
                        Wrap(
                          spacing: 8,
                          children: [
                            FilledButton.icon(
                              onPressed: busy ? null : exportReport,
                              icon: const Icon(Icons.download_outlined),
                              label: const Text('导出报告'),
                            ),
                            TextButton(
                              onPressed: busy || list.isEmpty ? null : clearLog,
                              child: const Text('清空日志'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  space,
                  Row(
                    children: [
                      Expanded(child: Text('操作日志  ·  ${rows.length} 条')),
                      FilterChip(
                        label: const Text('仅失败'),
                        selected: onlyFailed,
                        onSelected: (v) => setState(() => onlyFailed = v),
                      ),
                    ],
                  ),
                  space,
                  divider,
                  if (rows.isEmpty)
                    Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('暂无匹配的操作记录', style: context.fl.compact),
                    ),
                  for (final r in rows)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        r['success']
                            ? Icons.check_circle_outline
                            : Icons.error_outline,
                        color: r['success']
                            ? context.fl.primary
                            : context.fl.danger,
                      ),
                      title: Text(r['action']),
                      subtitle: Text(stamp(r['at']), style: context.fl.compact),
                      trailing: Text(
                        r['success'] ? '成功' : '失败',
                        style: TextStyle(
                          color: r['success']
                              ? context.fl.primary
                              : context.fl.danger,
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
