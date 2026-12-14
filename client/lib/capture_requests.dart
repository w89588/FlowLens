part of 'main.dart';

// Only retain a captured method and origin. Userinfo, paths, query parameters,
// fragments, headers and body never become part of the editor's initial state.
Json? _requestSeed(Json? session) {
  final r = session?['request'];
  if (r is! Map || r['url'] is! String) return null;
  final u = Uri.tryParse(r['url']);
  if (u == null ||
      !u.hasAuthority ||
      u.host.isEmpty ||
      !['http', 'https'].contains(u.scheme)) {
    return null;
  }
  return {
    'url': '${u.origin}/',
    'method': _templateMethods.contains(r['method']) ? r['method'] : 'GET',
  };
}

const _templateMethods = [
  'GET',
  'HEAD',
  'OPTIONS',
  'POST',
  'PUT',
  'PATCH',
  'DELETE',
];

extension _RequestCollections on _Desk {
  Future<void> _openRequests({bool create = false}) async {
    final gateway = local;
    final generationAtOpen = generation;
    bool active() =>
        mounted &&
        gateway != null &&
        !remote &&
        !gateway.remote &&
        gateway == local &&
        policy != null &&
        generationAtOpen == generation;
    if (gateway == null || !active()) return;
    final seed =
        detail['request'] != null &&
            _visibleRow(viewID) != null &&
            _matchesRow(detail)
        ? _requestSeed(detail)
        : null;
    if (create && seed == null) {
      notify('当前请求不可用，请重新选择一条 HTTP 会话');
      return;
    }
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _RequestCollection(
          gateway: gateway,
          create: create,
          seed: seed,
          active: active,
          visible: (row) =>
              active() &&
              policy!.matches(
                row,
                process:
                    routeByFlow[row['id']]?['process'] ?? row['processName'],
              ),
        ),
      ),
    );
  }
}

class _RequestCollection extends StatefulWidget {
  const _RequestCollection({
    required this.gateway,
    required this.active,
    required this.visible,
    required this.seed,
    required this.create,
  });
  final Gateway gateway;
  final bool Function() active;
  final bool Function(Json) visible;
  final Json? seed;
  final bool create;
  @override
  State<_RequestCollection> createState() => _RequestCollectionState();
}

class _RequestCollectionState extends State<_RequestCollection> {
  List<Json> entries = [], environments = [];
  final receipts = <(String, String)>[];
  String selected = '', query = '', issue = '';
  bool busy = false, confirming = false;
  bool get active => mounted && widget.active() && !widget.gateway.remote;
  Json? get env => environments.where((x) => x['id'] == selected).firstOrNull;

  Future<Json> local(Json body) async {
    if (!active) throw StateError('本机调试窗口已变更');
    final Json result = await widget.gateway.post('/flowlens/workspace', body);
    return result;
  }

  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  Future<void> load() async {
    final loaded = await updateBook({'action': 'collections'});
    if (loaded && active && widget.create && widget.seed != null) {
      await edit(seed: widget.seed);
    }
  }

  Future<bool> updateBook(Json operation) async {
    if (!active || busy) return false;
    setState(() {
      busy = true;
      issue = '';
    });
    try {
      final result = await local(operation);
      if (!active) return false;
      setState(() {
        entries = (result['requests'] as List? ?? []).cast<Json>().toList()
          ..sort(
            (a, b) => '${a['group']}/${a['name']}'.compareTo(
              '${b['group']}/${b['name']}',
            ),
          );
        environments = (result['environments'] as List? ?? []).cast<Json>();
        if (operation['action'] == 'env-save') {
          selected = environments.firstWhere(
            (x) => x['name'] == operation['environment']['name'],
          )['id'];
        }
        if (env == null) selected = '';
      });
      return true;
    } catch (e) {
      if (mounted) setState(() => issue = _bookMessage(e));
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> edit({bool environment = false, Json? old, Json? seed}) async {
    if (!active || busy) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _BookEditor(
        environment: environment,
        old: old,
        seed: seed,
        save: (item) async {
          final success = await updateBook({
            'action': environment ? 'env-save' : 'request-save',
            if (old != null) (environment ? 'environmentID' : 'id'): old['id'],
            (environment ? 'environment' : 'template'): item,
          });
          return success
              ? null
              : issue.isEmpty
              ? '当前窗口不可用，请重新打开工作台。'
              : issue;
        },
      ),
    );
  }

  Future<void> remove(Json row, {bool environment = false}) async {
    if (!active || busy) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(environment ? '删除环境？' : '删除请求模板？'),
        content: Text('将从本机移除「${row['name']}」，不影响已采集的会话。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (!active || yes != true) return;
    await updateBook({
      'action': environment ? 'env-delete' : 'request-delete',
      (environment ? 'environmentID' : 'id'): row['id'],
    });
  }

  Future<void> preview(Json item) async {
    if (!active || busy) return;
    setState(() {
      busy = true;
      issue = '';
    });
    bool sending = false;
    try {
      final spec = await local({
        'action': 'request-preview',
        'id': item['id'],
        'environmentID': selected,
      });
      if (!mounted || !active) return;
      final method = spec['method'] as String;
      final target = spec['url'] as String;
      final uri = Uri.tryParse(target);
      if (!_templateMethods.contains(method) ||
          uri == null ||
          !['http', 'https'].contains(uri.scheme) ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasFragment ||
          target.contains(RegExp(r'[{}\r\n]'))) {
        throw const FormatException('请求地址或方法无效');
      }
      final label = '${item['name']} · ${env?['name'] ?? '固定地址'}';
      setState(() => confirming = true);
      final yes = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          scrollable: true,
          title: const Text('确认本次请求'),
          content: SizedBox(
            width: 580,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: context.fl.compact),
                space,
                SelectableText(
                  '$method  $target',
                  style: mono.copyWith(color: context.fl.primary),
                ),
                space,
                divider,
                space,
                Text(
                  '不附带原始请求头、Cookie 或正文。当前调试规则可能修改请求，已开启的本地历史会按独立策略存档。',
                  style: context.fl.compact,
                ),
                space,
                Text(
                  '仅向已获授权的服务发送。此操作可能改变服务端数据。',
                  style: TextStyle(color: context.fl.danger),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('发送一次'),
            ),
          ],
        ),
      );
      if (mounted) setState(() => confirming = false);
      if (yes != true || !active) return;
      sending = true;
      // The single confirmed preview is the entire outbound specification.
      // Never copy a source ID, headers, cookies or the previous request body.
      final result = await widget.gateway.post(
        '/api/compose',
        <String, dynamic>{
          'method': method,
          'url': target,
          'headers': [],
          'body': '',
          'viaPipeline': true,
        },
      );
      if (!mounted || !active) return;
      final id = result?['flowId'];
      if (id is! String ||
          id.isEmpty ||
          !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(id)) {
        setState(() => issue = '已提交请求，未取得可比较的会话编号。请在 HTTP 列表确认结果。');
        return;
      }
      setState(() {
        receipts.add((id, label));
        if (receipts.length > 2) receipts.removeAt(0);
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已发送一次，可在 HTTP 列表查看结果。')));
    } catch (e) {
      if (mounted) {
        setState(
          () => issue = sending
              ? '提交结果不确定，请到 HTTP 列表核对。不会自动重试。'
              : _bookMessage(e),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> compare() async {
    if (busy || !active || receipts.length != 2) return;
    setState(() {
      busy = true;
      issue = '';
    });
    try {
      final pair = <Json>[];
      for (final hit in receipts) {
        if (!active) return;
        final Json session = await widget.gateway.read(
          '/api/sessions/${hit.$1}',
        );
        if (!active) return;
        if (session['id'] != hit.$1 || !widget.visible(session)) {
          setState(() => issue = '会话缺失或已被显示过滤隐藏。');
          return;
        }
        if (session['response'] == null || session['status'] == 'pending') {
          setState(() => issue = '尚未收到两次完整响应，请稍后手动查看或在 HTTP 列表核对。');
          return;
        }
        pair.add(_safeResponse(session, label: hit.$2));
      }
      if (!mounted || !active) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) =>
              _CompareRequests(pair.first, pair.last, responsesOnly: true),
        ),
      );
    } catch (_) {
      if (mounted) setState(() => issue = '无法读取两次响应。会话可能已清理，请到 HTTP 列表确认。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget item(Json row) {
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      title: Text(
        '${row['method']}  ·  ${row['name']}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        row['url'],
        style: context.fl.compact,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: busy ? null : () => edit(old: row),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton(
            onPressed: busy ? null : () => preview(row),
            child: const Text('预览'),
          ),
          PopupMenuButton<String>(
            enabled: !busy,
            tooltip: '管理请求',
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'edit', child: Text('编辑请求')),
              PopupMenuItem(value: 'remove', child: Text('删除请求')),
            ],
            onSelected: (s) => s == 'edit' ? edit(old: row) : remove(row),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final results = entries
        .where(
          (r) => '${r['group']} ${r['name']} ${r['url']} ${r['method']}'
              .toLowerCase()
              .contains(query),
        )
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('请求集合'),
        actions: [
          IconButton(
            tooltip: '刷新集合',
            onPressed: busy
                ? null
                : () => updateBook({'action': 'collections'}),
            icon: const Icon(Icons.refresh),
          ),
          TextButton.icon(
            onPressed: busy ? null : () => edit(),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('新建请求'),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: ListView(
              padding: const EdgeInsets.all(14),
              children: [
                Text(
                  '仅限本机授权调试。模板和环境加密保存，不保留请求头、正文或响应。选中环境后仍需逐次确认发送。',
                  style: context.fl.compact,
                ),
                space,
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        key: ValueKey(selected),
                        initialValue: selected,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: '调试环境'),
                        items: [
                          const DropdownMenuItem(
                            value: '',
                            child: Text('不使用环境'),
                          ),
                          for (final x in environments)
                            DropdownMenuItem(
                              value: x['id'],
                              child: Text(
                                x['name'],
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: busy
                            ? null
                            : (s) => setState(() => selected = s ?? ''),
                      ),
                    ),
                    gap,
                    IconButton(
                      onPressed: busy ? null : () => edit(environment: true),
                      tooltip: '新建环境',
                      icon: const Icon(Icons.add_circle_outline),
                    ),
                    if (env != null) ...[
                      IconButton(
                        onPressed: busy
                            ? null
                            : () => edit(environment: true, old: env),
                        tooltip: '编辑环境',
                        icon: const Icon(Icons.edit_outlined),
                      ),
                      IconButton(
                        onPressed: busy
                            ? null
                            : () => remove(env!, environment: true),
                        tooltip: '删除环境',
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ],
                  ],
                ),
                if (env != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      '${env!['baseUrl']} · ${env!['version']} · ${env!['locale']} · 第 ${env!['page']} 页，每页 ${env!['pageSize']} 条',
                      style: context.fl.compact.copyWith(
                        color: context.fl.primary,
                      ),
                    ),
                  ),
                if (widget.seed != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: busy ? null : () => edit(seed: widget.seed),
                      icon: const Icon(Icons.content_copy, size: 17),
                      label: const Text('从当前请求创建'),
                    ),
                  ),
                if (receipts.isNotEmpty) ...[
                  space,
                  divider,
                  space,
                  for (final e in receipts.indexed)
                    Text(
                      '${e.$1 == 0 ? 'A' : 'B'}  ·  ${e.$2.$2}',
                      style: context.fl.compact,
                    ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: busy || receipts.length != 2 ? null : compare,
                      icon: const Icon(Icons.difference_outlined, size: 18),
                      label: const Text('比较最近两次响应'),
                    ),
                  ),
                  Text(
                    '仅引用本页最近两次手动发送的会话。退出页面即清除引用。',
                    style: context.fl.compact,
                  ),
                ],
                space,
                if (busy && !confirming)
                  const LinearProgressIndicator(minHeight: 2),
                if (issue.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      issue,
                      style: TextStyle(color: context.fl.danger),
                    ),
                  ),
                TextField(
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: '搜索分组、请求名或地址',
                  ),
                  onChanged: (s) =>
                      setState(() => query = s.trim().toLowerCase()),
                ),
                space,
                if (results.isEmpty && !busy)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 36),
                    child: Center(
                      child: Text(
                        entries.isEmpty
                            ? '还没有模板。新建请求，或从 HTTP 详情提取站点。'
                            : '没有匹配的请求。',
                        style: context.fl.compact,
                      ),
                    ),
                  ),
                for (int i = 0; i < results.length; i++) ...[
                  if (i == 0 || results[i]['group'] != results[i - 1]['group'])
                    Padding(
                      padding: const EdgeInsets.only(
                        left: 8,
                        top: 16,
                        bottom: 4,
                      ),
                      child: Text(
                        results[i]['group'],
                        style: TextStyle(
                          color: context.fl.primary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  item(results[i]),
                  divider,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _bookMessage(Object e) {
  final msg = e.toString().replaceFirst('Exception: ', '');
  return msg.length < 130 && RegExp(r'^[\u4e00-\u9fa5]').hasMatch(msg)
      ? msg
      : '无法读取或保存本机请求集合，请检查工作台状态。';
}

class _BookEditor extends StatefulWidget {
  const _BookEditor({
    required this.environment,
    required this.old,
    required this.seed,
    required this.save,
  });
  final bool environment;
  final Json? old, seed;
  final Future<String?> Function(Json) save;
  @override
  State<_BookEditor> createState() => _BookEditorState();
}

class _BookEditorState extends State<_BookEditor> {
  late final Json draft = {
    'name': '',
    if (widget.environment) ...{
      'baseUrl': '',
      'version': 'v1',
      'locale': 'zh-CN',
      'page': '1',
      'pageSize': '20',
    } else ...{
      'group': '默认分组',
      'method': 'GET',
      'url': '{{baseUrl}}/{{version}}/',
    },
    ...?widget.seed,
    ...?widget.old,
  }..remove('id');
  String? issue;
  bool saving = false;
  Future<void> save() async {
    setState(() => saving = true);
    final values = draft.map((k, v) => MapEntry(k, v.toString().trim()));
    final message = await widget.save(values);
    if (!mounted) return;
    if (message == null) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      saving = false;
      issue = message;
    });
  }

  Widget field(
    String key,
    String label, {
    String? hint,
    bool numeric = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: TextFormField(
      key: ValueKey('book-$key'),
      initialValue: draft[key],
      enabled: !saving,
      autocorrect: false,
      enableSuggestions: false,
      maxLines: key == 'url' ? 4 : 1,
      minLines: 1,
      keyboardType: numeric ? TextInputType.number : TextInputType.text,
      decoration: InputDecoration(labelText: label, hintText: hint),
      onChanged: (s) => draft[key] = s,
    ),
  );
  @override
  Widget build(BuildContext context) {
    final env = widget.environment;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.all(12),
      title: Text('${widget.old == null ? '新建' : '编辑'}${env ? '环境' : '请求'}'),
      content: SizedBox(
        width: 580,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('只填写非敏感的调试参数，不要输入账号、口令、令牌或个人信息。', style: context.fl.compact),
            if (widget.seed != null)
              Text(
                '仅提取方法和站点。原路径、查询、片段、请求头和正文均已移除。',
                style: TextStyle(color: context.fl.primary),
              ),
            space,
            field('name', env ? '环境名称' : '请求名称'),
            if (env) ...[
              field(
                'baseUrl',
                '基础地址 · {{baseUrl}}',
                hint: 'http://127.0.0.1:8080',
              ),
              field('version', '接口版本 · {{version}}'),
              field('locale', '语言 · {{locale}}'),
              field('page', '页码 · {{page}}', numeric: true),
              field('pageSize', '每页条数 · {{pageSize}}', numeric: true),
            ] else ...[
              field('group', '分组'),
              DropdownButtonFormField<String>(
                initialValue: draft['method'],
                decoration: const InputDecoration(labelText: '方法'),
                items: [
                  for (final m in _templateMethods)
                    DropdownMenuItem(value: m, child: Text(m)),
                ],
                onChanged: saving ? null : (m) => draft['method'] = m,
              ),
              space,
              field('url', '地址模板'),
              Text(
                '使用固定 HTTP(S) 地址或 {{baseUrl}}。版本变量占完整路径段。仅允许 page、pageSize、size、limit、offset、lang、locale 参数。模板不附带正文。',
                style: context.fl.compact,
              ),
              space,
              const SelectableText(
                '{{baseUrl}}/{{version}}/items?page={{page}}&size={{pageSize}}&lang={{locale}}',
                style: mono,
              ),
            ],
            if (issue != null)
              Text(issue!, style: TextStyle(color: context.fl.danger)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: saving ? null : save,
          child: Text(env ? '保存环境' : '保存模板'),
        ),
      ],
    );
  }
}

final _privateField = RegExp(
  r'password|passwd|passcode|secret|token|auth|cookie|credential|privatekey|apikey|accesskey|session|signature|bearer|jwt|csrf|email|phone|mobile|address|^(pwd|sid|pin|otp|key|ssn|nonce)$|身份证|手机号|口令|密码|密钥|令牌',
  caseSensitive: false,
);
Json _safeResponse(Json row, {String? label}) {
  final source = row['response'] as Map?;
  final headers = source?['headers'];
  const safeHeaders = {
    'content-type',
    'content-language',
    'content-encoding',
    'cache-control',
  };
  final result = <String, dynamic>{
    'status': source?['status'],
    'size': source?['size'] ?? 0,
    if (headers is Map)
      'headers': <String, String>{
        for (final h in headers.entries)
          if (safeHeaders.contains(h.key.toString().toLowerCase()))
            h.key.toString().toLowerCase(): h.value.toString().split(';').first,
      },
  };
  var count = 0;
  dynamic clean(dynamic value, int level) {
    if (level > 36 || ++count > 10000) throw const FormatException();
    if (value is Map) {
      return <String, dynamic>{
        for (final e in value.entries)
          if (!_privateField.hasMatch(
                e.key.toString().replaceAll(RegExp(r'[\W_]'), ''),
              ) &&
              !_privateField.hasMatch(e.key.toString()))
            e.key.toString(): clean(e.value, level + 1),
      };
    }
    if (value is List) return [for (final v in value) clean(v, level + 1)];
    if (value is String &&
        (value.length > 180 ||
            _privateField.hasMatch(value) ||
            RegExp(r'[@?]|[A-Za-z0-9_-]{24}').hasMatch(value))) {
      return '（已隐藏）';
    }
    return value;
  }

  final body = source?['body'];
  if (body is String && body.isNotEmpty) {
    try {
      if (body.length > 512 * 1024) throw const FormatException();
      final decoded = jsonDecode(body);
      if (decoded is! Map && decoded is! List) throw const FormatException();
      result['body'] = clean(decoded, 0);
    } catch (_) {
      result['body'] = '（正文不可结构化对比）';
    }
  }
  return {
    'request': {'url': label ?? _requestSeed(row)?['url'] ?? '本机会话'},
    'response': result,
    'duration': row['duration'] ?? 0,
  };
}
