part of 'main.dart';

extension _Maintenance on _Desk {
  Future<void> backupLibrary(bool restore) async {
    if (remote || working || local == null) return;
    final api = local!;
    try {
      final file = restore ? await api.openBackup() : null;
      if (!mounted || restore && file == null) return;
      final values = await form(
        restore ? '恢复加密备份' : '导出加密配置库',
        {
          '备份密码': '',
          if (!restore) ...{'再次输入': '', '仅当前配置（不含历史）': false},
        },
        hint: restore ? '仅恢复可信来源的备份。导入前会预检所有配置并在本机保存原配置库副本。' : '请设置至少 10 个字符的独立密码。大配置库可仅备份当前已保存的配置，含订阅与本地覆盖，不含版本历史和其他来源。恢复会替换整个配置库。',
        secret: {'备份密码', '再次输入'},
        action: restore ? '下一步' : '加密并导出',
      );
      if (values == null || !mounted) return;
      final String password = values['备份密码'];
      if (password.runes.length < 10) {
        notify('密码至少需要 10 个字符');
        return;
      }
      if (!restore && values['再次输入'] != password) {
        notify('两次密码不一致');
        return;
      }
      if (restore &&
          !await confirm('替换本机配置库？', '现有配置和未保存的草稿会被替换。请先导出需要保留的内容。', '确认恢复')) {
        return;
      }
      if (!mounted) return;
      await perform(() async {
        if (restore) {
          await api.post('/flowlens/backup', {
            'action': 'import',
            'password': password,
            'file': base64Encode(file!),
          });
          batch.cancel();
          speeds.clear();
          nodes = {};
          mihomoDraft.replace(await api.read('/flowlens/config'));
          notify('配置库已恢复，网络入口仍为关闭状态');
        } else {
          final out = await api.bytes(
            '/flowlens/backup',
            method: 'POST',
            body: {
              'action': 'export',
              'password': password,
              if (values['仅当前配置（不含历史）'] == true) 'currentOnly': true,
            },
          );
          final name =
              'FlowLens-${DateTime.now().millisecondsSinceEpoch}.flowlens';
          final saved = await api.saveDownload(name, out);
          notify('加密配置库已保存到 $saved');
        }
      });
    } catch (e) {
      notify('$e'.replaceFirst('Exception: ', ''));
    }
  }
}
