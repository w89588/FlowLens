part of 'main.dart';

class _EndpointSamples {
  _EndpointSamples(this.endpoint);
  final String endpoint;
  int failed = 0, bytes = 0, count = 0;
  final durations = <int>[];
  int percentile(int pct) => durations.isEmpty
      ? 0
      : durations[(durations.length * pct / 100).ceil() - 1];
}

List<_EndpointSamples> _captureStats(Iterable<Json> rows) {
  final result = <String, _EndpointSamples>{};
  for (final row in rows) {
    final request = row['request'];
    if (request is! Map) continue;
    final uri = Uri.tryParse(request['url'] ?? '');
    if (uri == null) continue;
    final host = uri.hasAuthority ? uri.host : request['host'] ?? '';
    final name =
        '${request['method']}  $host${uri.hasPort ? ':${uri.port}' : ''}${uri.path.isEmpty ? '/' : uri.path}';
    final s = result.putIfAbsent(name, () => _EndpointSamples(name));
    s.count++;
    final response = row['response'];
    if (row['error'] != null ||
        row['blocked'] == true ||
        (response?['status'] ?? 0) >= 400) {
      s.failed++;
    }
    if (response?['size'] is int) s.bytes += response['size'] as int;
    if (row['duration'] is int) s.durations.add(row['duration'] as int);
  }
  for (final s in result.values) {
    s.durations.sort();
  }
  return result.values.toList();
}

Future<void> _showEndpointStats(BuildContext context, List<Json> rows) async {
  final samples = _captureStats(rows);
  String search = '', sort = 'count';
  await showDialog<void>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, change) {
        final list = samples
            .where((s) => s.endpoint.toLowerCase().contains(search))
            .toList();
        int by(_EndpointSamples s) => switch (sort) {
          'slow' => s.percentile(95),
          'failed' => s.failed,
          'size' => s.bytes,
          _ => s.count,
        };
        list.sort((a, b) {
          final d = by(b).compareTo(by(a));
          return d != 0 ? d : a.endpoint.compareTo(b.endpoint);
        });
        return AlertDialog(
          insetPadding: const EdgeInsets.all(12),
          title: const Text('接口统计'),
          content: SizedBox(
            width: 780,
            height: 540,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '当前列表快照 · ${rows.length} 条会话 · ${samples.length} 个接口。按方法和地址分组，忽略查询参数。',
                  style: context.fl.compact,
                ),
                space,
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        decoration: const InputDecoration(
                          hintText: '搜索接口',
                          prefixIcon: Icon(Icons.search),
                        ),
                        onChanged: (s) =>
                            change(() => search = s.toLowerCase().trim()),
                      ),
                    ),
                    gap,
                    DropdownButton<String>(
                      value: sort,
                      items: [
                        for (final e in const {
                          'count': '请求最多',
                          'slow': 'P95 最慢',
                          'failed': '失败最多',
                          'size': '响应最大',
                        }.entries)
                          DropdownMenuItem(value: e.key, child: Text(e.value)),
                      ],
                      onChanged: (s) => change(() => sort = s!),
                    ),
                  ],
                ),
                space,
                divider,
                Expanded(
                  child: ListView.separated(
                    itemCount: list.length,
                    separatorBuilder: (_, _) => divider,
                    itemBuilder: (_, i) {
                      final s = list[i];
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: SelectableText(s.endpoint, style: mono),
                        subtitle: Text(
                          '${s.count} 次 · 失败 ${s.failed} 次 (${(s.failed * 100 / s.count).toStringAsFixed(1)}%) · ${s.durations.isEmpty ? '暂无耗时' : 'P50 ${s.percentile(50)} ms  P95 ${s.percentile(95)} ms'} · ${(s.bytes / 1024).toStringAsFixed(1)} KiB',
                          style: context.fl.compact.copyWith(
                            color: s.failed > 0
                                ? context.fl.danger
                                : context.fl.primary,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                Text(
                  '失败包括拦截、网络错误及 HTTP 4xx / 5xx。耗时按有记录的会话计算。',
                  style: context.fl.compact,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    ),
  );
}

Future<void> _openCapturePreview(
  BuildContext context,
  Json session, {
  Gateway? gateway,
  ValueNotifier<int>? revision,
  Json? Function()? latest,
}) => Navigator.push<void>(
  context,
  MaterialPageRoute(
    builder: (_) {
      if (revision == null) return _MessagePair(session: session);
      return ValueListenableBuilder<int>(
        valueListenable: revision,
        builder: (c, _, _) {
          final item = latest?.call();
          if (item == null) {
            final route = ModalRoute.of(c);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (route?.isActive == true) route!.navigator?.removeRoute(route);
            });
            return const SizedBox.shrink();
          }
          return _CaptureAccess(
            signal: revision,
            visible: () => latest?.call() != null,
            child: _MessagePair(session: item, gateway: gateway),
          );
        },
      );
    },
  ),
);

class _MessagePair extends StatelessWidget {
  const _MessagePair({required this.session, this.gateway});
  final Json session;
  final Gateway? gateway;
  @override
  Widget build(BuildContext context) {
    final split = MediaQuery.sizeOf(context).width >= 800;
    Widget part(String name) => _PreviewPart(
      key: ValueKey(name),
      message: session[name],
      gateway: gateway,
      id: session['id'],
      source: name,
    );
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            '${session['request']['method']}   ${session['request']['url']}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: mono,
          ),
          bottom: split
              ? null
              : const TabBar(
                  tabs: [
                    Tab(text: '请求'),
                    Tab(text: '响应'),
                  ],
                ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              if (session['error'] != null)
                Text(
                  session['error'],
                  style: TextStyle(color: context.fl.danger),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              Expanded(
                child: split
                    ? Row(
                        children: [
                          Expanded(child: part('request')),
                          edge,
                          Expanded(child: part('response')),
                        ],
                      )
                    : TabBarView(children: [part('request'), part('response')]),
              ),
              divider,
              Padding(
                padding: EdgeInsets.all(8),
                child: Text(
                  '仅本地展示，不运行脚本，不加载外部链接。正文可能已截断。',
                  style: context.fl.compact,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _header(Map headers, String name) {
  for (final e in headers.entries) {
    if (e.key.toString().toLowerCase() == name) return e.value.toString();
  }
  return '';
}

// Treat HTML as untrusted text. Strip active or hidden sections with a bounded
// forward scan. Content is only passed to SelectableText, never a WebView.
String _htmlText(String text) {
  final result = StringBuffer();
  final lower = text.toLowerCase();
  var pos = 0;
  while (pos < text.length) {
    final open = text.indexOf('<', pos);
    if (open < 0) {
      result.write(text.substring(pos));
      break;
    }
    result.write(text.substring(pos, open));
    if (text.startsWith('<!--', open)) {
      final i = text.indexOf('-->', open + 4);
      if (i < 0) break;
      pos = i + 3;
      continue;
    }
    final end = text.indexOf('>', open);
    if (end < 0) break;
    final tag = text
        .substring(open + 1, end)
        .trim()
        .split(RegExp(r'\s+'))
        .first
        .toLowerCase();
    pos = end + 1;
    if (const {
      'script',
      'style',
      'head',
      'template',
      'iframe',
      'svg',
    }.contains(tag)) {
      final close = lower.indexOf('</$tag', pos);
      if (close < 0) break;
      final next = text.indexOf('>', close);
      if (next < 0) break;
      pos = next + 1;
    } else if (const {
      'br',
      'br/',
      '/p',
      '/div',
      '/li',
      '/article',
      '/h1',
      '/h2',
      '/h3',
      '/tr',
    }.contains(tag)) {
      result.writeln();
    }
  }
  return result
      .toString()
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
}

String _xmlText(String text) {
  // Keep entities, DTDs and attributes verbatim. Never resolve external XML.
  final out = StringBuffer();
  var depth = 0;
  for (final s in text.replaceAll(RegExp(r'>\s*<'), '>\n<').split('\n')) {
    final line = s.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('</') && depth > 0) depth--;
    out.writeln('${'  ' * depth}$line');
    if (line.startsWith('<') &&
        !line.startsWith('</') &&
        !line.startsWith('<?') &&
        !line.startsWith('<!') &&
        !line.endsWith('/>') &&
        !line.contains('</') &&
        depth < 24) {
      depth++;
    }
    if (out.length > 1048576) return text;
  }
  return out.toString().trimRight();
}

String _decodeForm(String body) {
  final out = StringBuffer();
  for (final pair in body.split('&')) {
    final eq = pair.indexOf('=');
    final key = eq < 0 ? pair : pair.substring(0, eq);
    final value = eq < 0 ? '' : pair.substring(eq + 1);
    out.writeln(
      '${Uri.decodeQueryComponent(key)}  =  ${Uri.decodeQueryComponent(value)}',
    );
  }
  return out.toString().trimRight();
}

String _multipart(String header, String body) {
  final boundary = RegExp(
    r'(?:;|\s)\s*boundary\s*=\s*"?([^";\r\n]{1,70})',
    caseSensitive: false,
  ).firstMatch(header)?.group(1);
  if (boundary == null) return body;
  final out = StringBuffer();
  for (final p in body.split('--$boundary').skip(1)) {
    if (p.startsWith('--')) break;
    final at = p.indexOf('\r\n\r\n');
    if (at < 0) continue;
    final info = p.substring(0, at);
    final key =
        RegExp(
          r'\bname="([^"]*)"',
          caseSensitive: false,
        ).firstMatch(info)?.group(1) ??
        '字段';
    final file = RegExp(
      r'\bfilename="([^"]*)"',
      caseSensitive: false,
    ).firstMatch(info)?.group(1);
    out.writeln(
      '$key  =  ${file == null ? p.substring(at + 4).trimRight() : '文件 $file'}',
    );
  }
  return out.isEmpty ? body : out.toString().trimRight();
}

(String, String) _captureFormatted(String type, String body) {
  if (body.length > 512 * 1024) return ('原文（较大）', body);
  final mime = type.toLowerCase().split(';').first.trim();
  try {
    if (mime == 'application/x-www-form-urlencoded') {
      return ('表单', _decodeForm(body));
    }
    if (mime == 'multipart/form-data') return ('表单', _multipart(type, body));
    if (mime == 'text/html') return ('HTML 文本', _htmlText(body));
    if (mime.endsWith('/xml') || mime.endsWith('+xml')) {
      return ('XML', _xmlText(body));
    }
    if (mime.contains('json') ||
        body.trimLeft().startsWith('{') ||
        body.trimLeft().startsWith('[')) {
      // Keep deeply nested or truncated input as plain text.
      var depth = 0;
      for (final code in body.codeUnits) {
        if (code == 91 || code == 123) depth++;
        if (code == 93 || code == 125) depth--;
        if (depth > 48) return ('原文（嵌套过深）', body);
      }
      final decoded = jsonDecode(body);
      final prettyBody = pretty.convert(decoded);
      if (prettyBody.length <= 2 * 1024 * 1024) return ('JSON', prettyBody);
    }
  } catch (_) {
    return ('原文（格式不完整）', body);
  }
  return ('文本', body);
}

bool _safeRaster(Uint8List b) {
  if (b.length < 24 || b.length > 6 * 1024 * 1024) return false;
  final data = ByteData.sublistView(b);
  bool size(int w, int h) =>
      w > 0 && h > 0 && w <= 8192 && h <= 8192 && w * h <= 12000000;
  if (data.getUint32(0) == 0x89504e47 &&
      data.getUint32(4) == 0x0d0a1a0a &&
      data.getUint32(12) == 0x49484452) {
    return size(data.getUint32(16), data.getUint32(20));
  }
  if (data.getUint16(0) != 0xffd8) return false;
  for (var i = 2; i + 9 < b.length;) {
    if (b[i] != 255) return false;
    final marker = b[i + 1], n = data.getUint16(i + 2);
    if (n < 2 || i + 2 + n > b.length) return false;
    if ((marker == 192 || marker == 193 || marker == 194) && n >= 8) {
      return size(data.getUint16(i + 7), data.getUint16(i + 5));
    }
    i += n + 2;
  }
  return false;
}

class _PreviewPart extends StatefulWidget {
  const _PreviewPart({
    super.key,
    required this.message,
    required this.gateway,
    required this.id,
    required this.source,
  });
  final Json? message;
  final Gateway? gateway;
  final String id, source;
  @override
  State<_PreviewPart> createState() => _PreviewPartState();
}

class _PreviewPartState extends State<_PreviewPart> {
  bool raw = false, busy = false;
  Uint8List? image;
  String issue = '';
  (String, String)? formatted;
  @override
  void didUpdateWidget(_PreviewPart old) {
    super.didUpdateWidget(old);
    if (old.message?['body'] != widget.message?['body'] ||
        old.message?['headers'] != widget.message?['headers']) {
      formatted = null;
    }
  }

  Future<void> loadImage() async {
    if (busy || widget.gateway == null) return;
    setState(() => busy = true);
    try {
      final data = await widget.gateway!.read(
        '/api/sessions/${Uri.encodeComponent(widget.id)}/body?source=${widget.source}',
      );
      if (!mounted) return;
      final s = data['base64'];
      if (data['tooLarge'] == true ||
          s is! String ||
          s.length > 8 * 1024 * 1024) {
        throw const FormatException();
      }
      final bytes = base64Decode(s);
      if (!_safeRaster(bytes)) throw const FormatException();
      setState(() => image = bytes);
    } catch (_) {
      if (mounted) {
        setState(() => issue = '无法预览。仅支持完整的 PNG / JPEG，最大 6 MiB、1200 万像素。');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.message;
    if (item == null) {
      return Center(child: Text('暂无响应', style: context.fl.compact));
    }
    final headers = (item['headers'] as Map?) ?? {};
    final type = _header(headers, 'content-type');
    final body = item['body'] as String? ?? '';
    final mime = type.split(';').first.trim().toLowerCase();
    final picture =
        mime == 'image/png' || mime == 'image/jpeg' || mime == 'image/jpg';
    final result = formatted ??= _captureFormatted(type, body);
    final text = raw ? body : result.$2;
    final request = widget.source == 'request';
    final label = request
        ? '请求  ·  ${item['method']}'
        : '响应  ·  ${item['status']}';
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color: request ? context.fl.primary : context.fl.secondary,
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            IconButton(
              tooltip: '查看 JSON 树',
              onPressed: () => openCaptureJson(context, item),
              icon: const Icon(Icons.account_tree_outlined, size: 18),
            ),
          ],
        ),
        if (request) SelectableText(item['url'] ?? '', style: mono),
        Text(
          '${item['size'] ?? 0} B  ·  ${type.isEmpty ? '未声明内容类型' : type}',
          style: context.fl.compact,
        ),
        space,
        divider,
        if (headers.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text('${request ? '请求头' : '响应头'}  ·  ${headers.length}'),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: SelectableText(
                  headers.entries.map((e) => '${e.key}: ${e.value}').join('\n'),
                  style: mono,
                ),
              ),
              space,
            ],
          ),
        if (body.isNotEmpty) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  raw ? '原文' : result.$1,
                  style: TextStyle(color: context.fl.primary),
                ),
              ),
              if (result.$1 != '文本')
                TextButton(
                  onPressed: () => setState(() => raw = !raw),
                  child: Text(raw ? '格式化' : '原文'),
                ),
              IconButton(
                tooltip: '复制正文',
                onPressed: () => _copyField(context, text),
                icon: const Icon(Icons.copy, size: 18),
              ),
            ],
          ),
          SelectableText(text.isEmpty ? '（无可见文本）' : text, style: mono),
        ] else if (picture && widget.gateway != null) ...[
          space,
          if (image != null)
            Image.memory(
              image!,
              cacheWidth: 1024,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) =>
                  Text('图片数据无效', style: context.fl.compact),
            )
          else if (issue.isNotEmpty)
            Text(issue, style: context.fl.compact)
          else if ((item['size'] ?? 0) > 6 * 1024 * 1024)
            Text('图片大于 6 MiB，已跳过预览。', style: context.fl.compact)
          else
            OutlinedButton.icon(
              onPressed: busy ? null : loadImage,
              icon: const Icon(Icons.image_outlined),
              label: Text(busy ? '加载中…' : '加载图片预览'),
            ),
        ] else ...[
          space,
          Text(
            (item['size'] ?? 0) == 0
                ? '无正文'
                : widget.gateway == null
                ? '历史记录仅保留正文文本预览。'
                : '未提供文本预览。',
            style: context.fl.compact,
          ),
        ],
      ],
    );
  }
}
