import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:procs/gateway.dart';
import 'package:procs/mcp_config.dart';

Future<void> _checkMcp(Gateway g) async {
  const path = '/procs/mcp';
  await g.post(path, {'enabled': true});
  final Json connection = await g.read(path);
  final config = McpClient.vsCode.render(
    connection['url'],
    connection['token'],
  );
  final Json server = jsonDecode(config)['servers']['flowlens'];
  final uri = Uri.parse(server['url']);
  expect(uri, g.base.resolve('/mcp'));
  Future<String> tools(int status) async {
    final request = await g.client.postUrl(uri);
    request.followRedirects = false;
    request.headers
      ..contentType = ContentType.json
      ..set('Accept', 'application/json, text/event-stream')
      ..set('Authorization', server['headers']['Authorization']);
    request.write('{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}');
    final response = await request.close().timeout(const Duration(seconds: 5));
    expect(response.statusCode, status);
    return utf8.decodeStream(response.timeout(const Duration(seconds: 5)));
  }

  final list = await tools(200);
  expect(list, contains('"search_sessions"'));
  expect(list, isNot(contains('"save_rule"')));
  expect(list, isNot(contains('"send_request"')));
  expect(list, contains('"list_breakpoints"'));
  expect(connection['permissions'], isEmpty);
  final Json updated = await g.post('$path/permissions', {
    'revision': connection['revision'],
    'permissions': ['breakpoints', 'rules'],
  });
  expect(updated['token'], connection['token']);
  final granted = await tools(200);
  expect(granted, contains('"save_breakpoint"'));
  expect(granted, contains('"save_rule"'));
  expect(granted, isNot(contains('"save_plugin"')));
  expect(granted, isNot(contains('"send_request"')));
  await g.post('$path/permissions', {
    'revision': updated['revision'],
    'permissions': [],
  });
  expect(await tools(200), isNot(contains('"save_breakpoint"')));
  await g.post(path, {'enabled': false});
  await tools(403);
}

void main() {
  final binary = Platform.environment['PROCS_RELEASE_DIR'];
  final port = Platform.environment['PROCS_USB_LOCAL'];
  final code = Platform.environment['PROCS_USB_PIN'];
  final system = Platform.isLinux ? 'Linux' : 'Windows';
  test('Packaged $system core starts closed and stops on disconnect', () async {
    final temp = await Directory.systemTemp.createTemp('procs-test-');
    try {
      final g = await Gateway.start(
        executableDir: Directory(binary!),
        isolatedHome: temp,
      );
      try {
        final status = await g.read('/procs/status');
        expect(status['port'], 0);
        expect(status['capture']['mode'], 'off');
        if (Platform.isWindows) {
          expect(status['mcp'], false);
          await _checkMcp(g);
        } else {
          expect(status.containsKey('mcp'), isFalse);
          await expectLater(g.read('/procs/mcp'), throwsException);
          await expectLater(
            g.post('/procs/system', {'enabled': true}),
            throwsException,
          );
          await expectLater(
            Gateway.start(executableDir: Directory(binary), isolatedHome: temp),
            throwsException,
          );
        }
        expect(status['system'], false);
        expect(status['tun'], false);
        expect(status['paired'], false);
        expect(status['warning'], '');
        expect(status['https']['enabled'], false);
        expect(status['preferredPort'], 17891);
        expect(status['startup'], isA<bool>());
        expect(status['theme'], 'system');
        expect(status['sidebarCollapsed'], isFalse);
        expect(status['captureSidebarCollapsed'], isFalse);
        await g.post('/procs/sidebar', {'window': 'main', 'collapsed': true});
        await g.post('/procs/sidebar', {
          'window': 'capture',
          'collapsed': true,
        });
        await g.post('/procs/sidebar', {'window': 'main', 'collapsed': false});
        expect(status['preferredLan'], false);
        expect(status['lan'], false);
        final overview = await g.read('/procs/dashboard');
        expect(overview['uptime'], 0);
        expect(overview['connections'], 0);
        expect(overview['recent'], isEmpty);
        await g.post('/procs/theme', {'mode': 'dark'});
        expect((await g.read('/procs/report'))['version'], '0.18.1');
        expect((await g.read('/procs/app-update'))['stage'], 'idle');
        if (Platform.isWindows) {
          final broker = await g.read('/procs/tun-service');
          expect(broker['tun'], isFalse);
          expect(broker['busy'], isFalse);
          expect(broker['service']['manageable'], isFalse);
          expect(broker['service']['message'], contains('便携版'));
        } else {
          await expectLater(g.read('/procs/tun-service'), throwsException);
        }
        expect(
          (await g.liveEvents().first.timeout(
            const Duration(seconds: 5),
          ))['kind'],
          'ready',
        );
        final net = await g.read('/procs/network');
        final smart = await g.read('/procs/smart-routing');
        expect(smart['enabled'], isNot(true));
        expect(smart['running'], false);
        final health = await g.read('/procs/network-health');
        expect(health['scenes']['enabled'], false);
        expect(health['scenes']['items'], isEmpty);
        final env = await g.post('/procs/workspace', {
          'action': 'env-save',
          'environment': {
            'baseUrl': 'https://local.procs.test',
            'name': '本地测试',
            'version': 'v2',
            'locale': 'zh-CN',
            'page': '2',
            'pageSize': '20',
          },
        });
        final book = await g.post('/procs/workspace', {
          'action': 'request-save',
          'template': {
            'method': 'GET',
            'group': '示例',
            'name': '列表',
            'url': '{{baseUrl}}/{{version}}/items?page={{page}}',
          },
        });
        final rendered = await g.post('/procs/workspace', {
          'action': 'request-preview',
          'id': book['requests'].single['id'],
          'environmentId': env['environments'].single['id'],
        });
        expect(rendered['url'], 'https://local.procs.test/v2/items?page=2');
        expect(await g.list('/api/sessions'), isEmpty);
        await g.post('/procs/network', {
          ...net['settings'],
          'mtu': 1420,
          'exclude': ['192.168.1.9/24'],
        });
        await g.post('/procs/port', {'port': 17895});
        await g.post('/procs/filters', {
          'hosts': ['*.example.test'],
        });
        await g.post('/procs/profile', {
          'profile': {
            'yaml': '''
mode: rule
hosts:
  local.procs.test: 192.0.2.11
proxy-groups:
  - {name: SELECT, type: select, proxies: [DIRECT, REJECT]}
rules:
  - DOMAIN,a.test,DIRECT
  - DOMAIN,b.test,DIRECT
  - DOMAIN,c.test,SELECT
  - DOMAIN,d.test,REJECT
  - GEOIP,PRIVATE,DIRECT,no-resolve
  - GEOIP,CN,SELECT,no-resolve
  - GEOSITE,CN,SELECT
  - MATCH,DIRECT
''',
          },
        });
        final localDns = await g.post('/procs/dns-test', {
          'domain': 'local.procs.test',
        });
        expect(localDns['source'], 'hosts');
        expect(localDns['answers'], ['192.0.2.11']);
        final profile = await g.read('/procs/config');
        expect(profile['rules'][4], 'GEOIP,PRIVATE,DIRECT,no-resolve');
        final checked = await g.post('/procs/config', {
          'revision': profile['revision'],
          'changes': <String, dynamic>{},
          'checkOnly': true,
          'inspect': true,
        });
        expect(checked['valid'], true);
        final simulation = await g.post('/procs/config', {
          'revision': profile['revision'],
          'changes': <String, dynamic>{},
          'checkOnly': true,
          'sample': {'host': 'c.test', 'port': 443, 'trace': true},
        });
        expect(simulation['simulation']['matched'], 3);
        expect(simulation['simulation']['chain'], ['SELECT', 'DIRECT']);
        final preview = await g.post('/procs/config', {
          'revision': profile['revision'],
          'changes': {
            'app-policies': [
              {'process': 'demo.exe', 'target': 'REJECT', 'capture': true},
            ],
          },
          'checkOnly': true,
          'sample': {
            'host': 'c.test',
            'process': 'demo.exe',
            'port': 443,
            'trace': true,
          },
        });
        expect(preview['captureApps'], ['demo.exe']);
        expect(preview['simulation']['result'], 'REJECT');
        expect(preview['simulation']['before']['chain'], ['SELECT', 'DIRECT']);
        expect((await g.read('/procs/status'))['capture']['mode'], 'off');
        final graph = await g.read('/procs/topology');
        expect(graph['nodes'], isNotEmpty);
        expect(graph['mode'], 'rule');
        expect(
          (await g.read('/procs/config'))['revision'],
          profile['revision'],
        );
        final changes = {
          'revision': profile['revision'],
          'changes': {
            'mode': 'direct',
            'dns': {
              'nameserver': ['223.5.5.5'],
              'enable': true,
            },
          },
        };
        await g.post('/procs/config', {...changes, 'checkOnly': true});
        expect((await g.read('/procs/config'))['mode'], 'rule');
        await g.post('/procs/config', changes);
        await expectLater(g.post('/procs/config', changes), throwsException);
        final backup = await g.bytes(
          '/procs/backup',
          method: 'POST',
          body: {'action': 'export', 'password': 'only-in-temporary-test'},
        );
        expect(
          utf8.decode(backup, allowMalformed: true),
          isNot(contains('a.test')),
        );
        await expectLater(
          g.post('/procs/backup', {
            'action': 'import',
            'password': 'wrong-password',
            'file': base64Encode(backup),
          }),
          throwsException,
        );
        await g.post('/procs/mode', {'mode': 'rule'});
        await g.post('/procs/backup', {
          'action': 'import',
          'password': 'only-in-temporary-test',
          'file': base64Encode(backup),
        });
        expect((await g.read('/procs/config'))['mode'], 'direct');
        final library = await g.read('/procs/library');
        final file = {
          'revision': library['revision'],
          'format': 'json',
          'yaml': '{"mode":"rule","rules":["MATCH,DIRECT"]}',
        };
        final summary = await g.post('/procs/library', {
          ...file,
          'action': 'file-check',
        });
        expect(summary['rules'], 1);
        final added = await g.post('/procs/library', {
          ...file,
          'action': 'create',
          'name': '本机文件测试',
        });
        expect(added['active'], library['active']);
        expect(added['createdID'], isNotEmpty);
        expect(added['applied'], isFalse);
        final log = jsonEncode(await g.read('/procs/report'));
        expect(log, isNot(contains('本机文件测试')));
        expect(log, isNot(contains('a.test')));
        expect(log, isNot(contains('only-in-temporary-test')));
        final ca = await g.caStatus();
        expect(ca['sha256'], matches(RegExp(r'^[A-F0-9]{64}$')));
        expect(ca['valid'], true);
        expect(ca['trusted'], false);
        expect(await g.list('/api/server-certs'), isEmpty);
        expect(await g.list('/api/tun/decrypt-bypass'), isEmpty);
        expect(await g.list('/procs/https/diagnostics'), isEmpty);
        final https = await g.post('/procs/https', {
          'enabled': true,
          'mode': 'allow',
          'allow': ['Localhost'],
        });
        expect(https['allow'], ['localhost']);
        expect(https['enabled'], true);
        expect((await g.read('/procs/status'))['capture']['mode'], 'off');
        expect(await Directory('${temp.path}/Procs').exists(), true);
        await g.post('/procs/start', {'port': 0});
        final active = await g.read('/procs/status');
        expect(active['port'], greaterThan(0));
        expect(await g.list('/procs/history'), isEmpty);
        // Verify the packaged mixed listener reports the actual inbound,
        // independently of Windows proxy settings and packet capture.
        final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 4)
          ..findProxy = (_) => 'PROXY 127.0.0.1:${active['port']}';
        var requests = 0;
        origin.listen((request) async {
          requests++;
          request.response.write('local-ok');
          await request.response.close();
        });
        try {
          final request = await client.get('127.0.0.1', origin.port, '/probe');
          final response = await request.close().timeout(
            const Duration(seconds: 6),
          );
          expect(await utf8.decoder.bind(response).join(), 'local-ok');
          expect(requests, 1);
          final recent = (await g.read('/procs/dashboard'))['recent'] as List;
          expect(recent, hasLength(1));
          expect(recent.single['inbound'], 'HTTP');
          expect(recent.single['network'], 'TCP');
          expect(await g.list('/api/sessions'), isEmpty);
        } finally {
          client.close(force: true);
          await origin.close(force: true);
        }
        expect(await g.list('/api/breakpoints'), isEmpty);
        expect(await g.list('/api/plugins'), isNotEmpty);
        expect((await g.read('/procs/status'))['capture']['mode'], 'off');
        await g.post('/procs/stop');
        expect((await g.read('/procs/status'))['port'], 0);
        // Persist the preference with the listener stopped. Do not expose a
        // live LAN proxy on the host during a packaged integration test.
        await g.post('/procs/lan', {'enabled': true});
        final stopped = await g.read('/procs/status');
        expect(stopped['preferredLan'], true);
        expect(stopped['lan'], false);
      } finally {
        g.close();
        expect(
          await g.worker!.exitCode.timeout(const Duration(seconds: 10)),
          0,
        );
      }
      final restarted = await Gateway.start(
        executableDir: Directory(binary),
        isolatedHome: temp,
      );
      try {
        final restored = await restarted.read('/procs/status');
        expect(restored['theme'], 'dark');
        expect(restored['sidebarCollapsed'], isFalse);
        expect(restored['captureSidebarCollapsed'], isTrue);
        expect(restored['preferredLan'], true);
        expect(restored['port'], 0);
        expect(restored['lan'], false);
        await restarted.post('/procs/lan', {'enabled': false});
        expect((await restarted.read('/procs/status'))['preferredLan'], false);
        final net = await restarted.read('/procs/network');
        expect(net['settings']['exclude'], ['192.168.1.0/24']);
        expect(net['settings']['mtu'], 1420);
        final persistedBook = await restarted.post('/procs/workspace', {
          'action': 'collections',
        });
        expect(persistedBook['requests'].single['name'], '列表');
        expect(persistedBook['environments'].single['name'], '本地测试');
        final stored = await restarted.read('/procs/library');
        expect(stored['entries'].last['name'], '本机文件测试');
        expect(stored['entries'].last['id'], isNot(stored['active']));
        final current = await restarted.read('/procs/config');
        expect(current['mode'], 'direct');
        expect(current['dns']['nameserver'], ['223.5.5.5']);
        expect((await restarted.read('/procs/status'))['preferredPort'], 17895);
        expect((await restarted.read('/procs/filters'))['hosts'], [
          '*.example.test',
        ]);
        final saved = await restarted.read('/procs/https');
        expect(saved['enabled'], false);
        expect(saved['allow'], ['localhost']);
      } finally {
        restarted.close();
        expect(
          await restarted.worker!.exitCode.timeout(const Duration(seconds: 10)),
          0,
        );
      }
    } finally {
      await temp.delete(recursive: true);
    }
  }, skip: binary == null);
  test('Pair over a real USB forward with a one-use code', () async {
    final g = await Gateway.usb(int.parse(port!), code!);
    try {
      final mobileStatus = await g.read('/procs/status');
      expect(mobileStatus['paired'], true);
      expect(mobileStatus.containsKey('libraryRevision'), false);
      expect(mobileStatus.containsKey('sceneTicket'), false);
      expect(mobileStatus.containsKey('smartRevision'), false);
      expect(mobileStatus.containsKey('subscriptionNotice'), false);
      expect(await g.list('/api/sessions'), isA<List<Json>>());
      expect(
        (await g.liveEvents().first.timeout(
          const Duration(seconds: 5),
        ))['kind'],
        'ready',
      );
      for (final path in [
        'profile',
        'config',
        'library',
        'tun-service',
        'report',
        'backup',
        'app-update',
        'network',
        'geo',
        'workspace',
        'topology',
        'network-health',
        'dns-test',
        'smart-routing',
      ]) {
        await expectLater(g.read('/procs/$path'), throwsException);
      }
      await expectLater(Gateway.usb(int.parse(port), code), throwsException);
    } finally {
      g.close();
    }
  }, skip: port == null || code == null);
}
