import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flowlens/capture_endpoint.dart';
import 'package:flowlens/capture_filter.dart';

void main() {
  test('同一连接的域名、地址和端口统一展示，IPv6 不重复或丢失端口', () {
    final ipv4 = CaptureEndpoint({
      'host': 'Probe.Test.',
      'target': '192.0.2.15:8443',
      'ip': '192.0.2.15',
    });
    expect(ipv4.primary, 'probe.test:8443');
    expect(ipv4.secondary, ['192.0.2.15']);
    expect(ipv4.ipOnly, isFalse);
    final ipv6 = CaptureEndpoint({
      'host': 'probe.test:443',
      'target': '[2001:0db8::15]:8443',
      'ip': '2001:db8::15',
    });
    expect(ipv6.primary, 'probe.test:8443');
    expect(ipv6.secondary, ['2001:db8::15']);
    final onlyIp = CaptureEndpoint({
      'target': '[2001:db8::15]:443',
      'ip': '2001:db8::15',
    });
    expect(onlyIp.primary, '[2001:db8::15]:443');
    expect(onlyIp.ipOnly, isTrue);
    expect(onlyIp.secondary, isEmpty);
    expect(CaptureEndpoint({'target': '2001:db8::15'}).primary, '2001:db8::15');
    expect(CaptureEndpoint({'host': 'probe.test'}).primary, 'probe.test');
  });

  test('域名和原始目标均可筛选连接，别名排除优先且不允许借用别名显示其他请求', () {
    final route = <String, dynamic>{
      'host': 'probe.test',
      'target': '[2001:db8::15]:443',
      'ip': '192.0.2.15',
      'process': 'UID 0',
      'flow': 'f',
    };
    for (final value in ['*.test', '2001:db8::15', '192.0.2.15']) {
      final byAlias = CaptureFilter.fromInputs({
        'hosts': value,
        'apps': 'UID 0',
      });
      expect(byAlias.matches(route), isTrue);
      expect(
        byAlias.matches({
          ...route,
          'request': {'url': 'https://other.invalid/'},
        }),
        isFalse,
      );
      final blocked = CaptureFilter.fromInputs({
        'hosts': 'probe.test',
        'excludeHosts': value,
      });
      expect(blocked.matches(route), isFalse);
      expect(
        blocked.matchesLinkedRoute(
          {
            'id': 'f',
            'request': {'url': 'https://probe.test/'},
          },
          route,
          process: 'UID 0',
        ),
        isFalse,
      );
    }
  });

  test('分流关联必须是同一会话，优先排除原始进程、目标别名和地址', () {
    final filters = CaptureFilter.fromInputs({
      'excludeHosts': 'hidden.test,192.0.2.15',
      'excludeApps': 'hidden.exe',
      'statuses': '2xx',
      'methods': 'GET',
      'paths': '/view',
    });
    final http = <String, dynamic>{
      'id': 'f',
      'request': {'method': 'GET', 'url': 'https://example.test/view'},
      'response': {'status': 200},
    };
    final route = <String, dynamic>{
      'flow': 'f',
      'target': 'example.test:443',
      'process': 'test.exe',
    };
    bool match(Map<String, dynamic> record) =>
        filters.matchesLinkedRoute(http, record, process: 'test.exe');
    expect(match(route), isTrue);
    expect(match({...route, 'flow': 'another'}), isFalse);
    expect(match({...route, 'host': 'hidden.test'}), isFalse);
    expect(match({...route, 'ip': '192.0.2.15'}), isFalse);
    expect(match({...route, 'process': 'hidden.exe'}), isFalse);
    expect(
      filters.matches({
        ...http,
        'processName': 'hidden.exe',
      }, process: 'test.exe'),
      isFalse,
    );
    expect(filters.matches(route), isFalse);
  });

  test(
    'AND across fields, OR within fields, exclusions and persisted JSON',
    () {
      final rules = CaptureFilter.fromInputs({
        'apps': 'Web Client.exe，Companion.Exe\ncom.example',
        'hosts': '*.Example.com, other.test',
        'methods': 'GET post get',
        'statuses': '2xx, 400 - 499, 503',
        'paths': '/api/, /login',
        'excludeApps': 'companion.exe',
        'excludeHosts': '*.static.example.com',
        'excludeMethods': 'post',
        'excludeStatuses': '404, 430-460',
        'excludePaths': '/secret/',
      });
      final restored = CaptureFilter.fromJson(jsonDecode(jsonEncode(rules)));
      expect(restored.signature, rules.signature);
      expect(restored.values('methods'), ['GET', 'POST']);
      bool accepts({
        String app = 'WEB CLIENT.EXE',
        String host = 'api.example.com',
        String method = 'get',
        int code = 200,
        String path = '/Api/v1',
      }) => restored.matches({
        'processName': app,
        'request': {'method': method, 'url': 'https://$host:8443$path'},
        'response': {'status': code},
      });
      expect(accepts(), isTrue);
      expect(
        accepts(
          app: 'com.example',
          host: 'EXAMPLE.COM.',
          path: '/login',
          code: 499,
        ),
        isTrue,
      );
      expect(accepts(host: 'a.b.example.com', code: 503), isTrue);
      expect(accepts(app: 'companion.exe'), isFalse);
      expect(accepts(app: 'com.example.extra'), isFalse);
      expect(accepts(host: 'wrongexample.com'), isFalse);
      expect(accepts(host: 'example.com.evil.test'), isFalse);
      expect(accepts(host: 'x.static.example.com'), isFalse);
      expect(accepts(host: 'example.com@evil.test'), isFalse);
      expect(accepts(method: 'post'), isFalse);
      expect(accepts(method: 'put'), isFalse);
      for (final status in [404, 430, 455, 460, 500, 600]) {
        expect(accepts(code: status), isFalse);
      }
      expect(accepts(path: '/secret/api/'), isFalse);
      expect(accepts(path: '/api/%73ecret/1'), isFalse);
      expect(accepts(path: '/x?q=/api/'), isFalse);
    },
  );

  test('Connections, streams, WebSocket and missing metadata', () {
    final policy = CaptureFilter.fromInputs({
      'hosts': '*.example.test,[::1]',
      'apps': 'client.exe',
    });
    final ws = {
      'url': 'wss://chat.example.test/feed',
      'status': 'open',
      'processName': 'client.exe',
    };
    expect(policy.matches(ws), isTrue);
    expect(
      policy.matches({'target': '[::1]:443', 'process': 'client.exe'}),
      isTrue,
    );
    expect(
      policy.matches({'target': 'a.example.test:8443'}, process: 'CLIENT.exe'),
      isTrue,
    );
    expect(policy.matches({'target': 'a.example.test:8443'}), isFalse);
    final byHttp = CaptureFilter.fromInputs({
      'methods': 'POST',
      'statuses': '2xx',
      'paths': '/stream',
    });
    final stream = {
      'url': 'https://a.example.test/stream',
      'kind': 'grpc',
      'method': 'POST',
      'statusCode': 200,
    };
    expect(byHttp.matches(stream), isTrue);
    expect(byHttp.matches({...stream, 'method': 'GET'}), isFalse);
    expect(byHttp.matches(ws), isFalse);
    expect(
      CaptureFilter.fromInputs({'excludeStatuses': '500'}).matches(ws),
      isFalse,
    );
    expect(
      CaptureFilter.fromInputs({'excludePaths': '/internal'})
          .matches({'target': 'domain:80'}),
      isFalse,
    );
  });

  test('Invalid persisted rules fail closed', () {
    for (final value in [
      null,
      false,
      {'apps': null},
      {'hosts': 'bad'},
      {'newRule': []},
      {
        'statuses': [500],
      },
    ]) {
      expect(() => CaptureFilter.fromJson(value), throwsFormatException);
    }
    for (final token in [
      '600',
      '-200',
      '200-100',
      '3x',
      '5xx-6xx',
      '201-',
      '0',
    ]) {
      expect(
        () => CaptureFilter.fromInputs({'statuses': token}),
        throwsFormatException,
      );
    }
    for (final host in [
      '*',
      'http://x.test',
      'x.test/path',
      'x.test:80',
      '*bad.com',
      '*.127.0.0.1',
    ]) {
      expect(
        () => CaptureFilter.fromInputs({'hosts': host}),
        throwsFormatException,
      );
    }
    expect(CaptureFilter.fromJson({}).active, isFalse);
  });
}
