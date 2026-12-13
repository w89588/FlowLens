import 'dart:convert';

/// Client-specific envelopes around FlowLens's existing Streamable HTTP endpoint.
enum McpClient {
  claude('Claude Code', '合并到 ~/.claude.json 或项目根目录的 .mcp.json。'),
  cursor('Cursor', '合并到 ~/.cursor/mcp.json 或项目下的 .cursor/mcp.json。'),
  codeBuddy(
    'CodeBuddy Code CLI',
    '合并到 ~/.codebuddy/.mcp.json 或项目根目录的 .mcp.json。',
  ),
  zcode('ZCode', '在「设置 → MCP 服务器 → 新建 MCP 服务器」的「完整配置」中粘贴 JSON。'),
  trae('TRAE', '在「设置 → MCP → 添加 → 手动添加」中粘贴 JSON。'),
  vsCode(
    'VS Code',
    '运行「MCP: Open User Configuration」，或合并到工作区的 .vscode/mcp.json。',
  ),
  windsurf('Windsurf', '合并到 ~/.codeium/windsurf/mcp_config.json。'),
  codex('Codex', '合并到 ~/.codex/config.toml。已有同名段落时，替换该段即可。'),
  deepSeek(
    'DeepSeek Harness',
    r'合并到 $DSH_HOME/profiles/web/cordis.patch.yml，其他配置请把 web 换成对应名称。',
  ),
  openCode(
    'OpenCode',
    'OpenCode v2 使用 mcp.servers。合并到 ~/.config/opencode/opencode.json 或项目的 opencode.json。',
  ),
  openCodeV1(
    'OpenCode v1',
    '旧版使用 mcp。合并到 ~/.config/opencode/opencode.json 或项目的 opencode.json。',
  ),
  pi('Pi', '使用 pi-mcp-adapter 时，合并到项目的 .mcp.json 或 ~/.config/mcp/mcp.json。'),
  cherry('Cherry Studio', '在「设置 → MCP 服务器 → 添加服务器 → 导入 JSON」中粘贴配置。'),
  qoder('Qoder', '在「设置 → MCP → 手动添加」中粘贴 JSON。'),
  workBuddy(
    'WorkBuddy',
    '在「插件 → MCP 服务器 → 配置 MCP」中粘贴，或合并到 ~/.workbuddy/mcp.json。',
  ),
  antigravity(
    'Antigravity',
    '合并到 ~/.gemini/config/mcp_config.json 或项目的 .agents/mcp_config.json。',
  ),
  generic('通用 HTTP', '选择 Streamable HTTP，填写服务地址和 Authorization 请求头。');

  const McpClient(this.label, this.hint);
  final String label, hint;

  String get format => switch (this) {
    codex => 'TOML',
    deepSeek => 'YAML',
    _ => 'JSON',
  };

  String render(String url, String token) {
    final auth = 'Bearer $token';
    if (this == codex) {
      return '[mcp_servers.flowlens]\n'
          'url = ${jsonEncode(url)}\n'
          'http_headers = { Authorization = ${jsonEncode(auth)} }';
    }
    if (this == deepSeek) {
      return '''- insert:
    - id: mcp-flowlens
      name: '@deepseek-ai/dsh-mcp-client'
      config:
        serverName: flowlens
        transport: streamable-http
        url: ${jsonEncode(url)}
        headers:
          Authorization: ${jsonEncode(auth)}''';
    }

    final headers = {'Authorization': auth};
    final server = switch (this) {
      cursor || trae || pi || qoder || workBuddy => {'url': url},
      windsurf || antigravity => {'serverUrl': url},
      openCode || openCodeV1 => {'type': 'remote', 'url': url, 'oauth': false},
      cherry => {
        'name': 'flowlens',
        'type': 'streamableHttp',
        'baseUrl': url,
        'isActive': true,
      },
      _ => {'type': 'http', 'url': url},
    };
    final entry = {...server, 'headers': headers};
    final named = {'flowlens': entry};
    final config = switch (this) {
      vsCode => {'servers': named},
      openCode => {
        'mcp': {'servers': named},
      },
      openCodeV1 => {'mcp': named},
      generic => entry,
      _ => {'mcpServers': named},
    };
    return const JsonEncoder.withIndent('  ').convert(config);
  }
}
