import 'dart:io';

import 'package:flowlens/usb_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const adb = UsbBridge(harmony: false);
  const hdc = UsbBridge(harmony: true);
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('FlowLens USB ');
  });
  tearDown(() => root.delete(recursive: true));

  Future<String> executable(String relative) async {
    final file = File.fromUri(root.uri.resolve(relative));
    await file.create(recursive: true);
    return file.path;
  }

  test(
    'locates SDK tools without PATH and honors quoted manual paths',
    () async {
      final path = await executable('platform-tools/${adb.filename}');
      final manual = await executable('自选 路径/${adb.filename}');
      final env = {'ANDROID_SDK_ROOT': root.path, 'PATH': '.'};
      expect(
        await adb.locate(environment: env, appDirectory: '${root.path}/app'),
        path,
      );
      expect(await adb.locate(environment: env, input: '"$manual"'), manual);
      expect(
        await adb.locate(environment: env, input: File(manual).parent.path),
        manual,
      );
      expect(await adb.locate(environment: env, input: 'missing/adb'), isNull);
      expect(await hdc.locate(environment: env, input: manual), isNull);
      expect(await adb.locate(environment: {}, appDirectory: root.path), path);
      expect(
        await adb.locate(
          environment: {'PATH': File(manual).parent.path},
          appDirectory: '${root.path}/app',
        ),
        manual,
      );
    },
  );

  test(
    'discovers the Windows scrcpy companion outside PATH via Scoop',
    () async {
      final path = await executable('apps/scrcpy/current/adb.exe');
      final env = {'PATH': r'.;' + root.path + r'\shims'};
      expect(await adb.locate(environment: env, appDirectory: root.path), path);
    },
    skip: !Platform.isWindows,
  );

  test('finds HDC in a DevEco SDK', () async {
    final path = await executable(
      'sdk/default/openharmony/toolchains/${hdc.filename}',
    );
    expect(
      await hdc.locate(
        environment: {'DEVECO_HOME': root.path},
        appDirectory: root.path,
      ),
      path,
    );
  });

  test(
    'checks USB state and requires an explicit target for multiple devices',
    () {
      for (final item in {
        'List of devices attached\n': '未找到设备',
        'ABC\tunauthorized\n': '授权',
        'ABC\toffline\n': '离线',
        'ABC\tdevice\nDEF\tdevice\n': '多台设备',
      }.entries) {
        expect(
          () => adb.adbTarget(item.key, ''),
          throwsA(predicate((e) => e.toString().contains(item.value))),
        );
      }
      expect(() => adb.adbTarget('ABC\tdevice', 'DEF'), throwsException);
      expect(adb.adbTarget('ABC\tdevice\nDEF\tdevice', 'DEF'), 'DEF');
    },
  );

  test('ADB pins the selected serial for both forward and cleanup', () async {
    final calls = <String>[];
    final link = await adb.forward(
      'adb',
      '',
      37219,
      run: (path, args) async {
        calls.add(args.join(' '));
        return ProcessResult(
          1,
          0,
          args.first == 'devices'
              ? 'List of devices attached\r\nABC\tdevice\r\n'
              : '50001\r\n',
          '',
        );
      },
    );
    expect(link.port, 50001);
    await link.close();
    expect(calls, [
      'devices',
      '-s ABC forward tcp:0 tcp:37219',
      '-s ABC forward --remove tcp:50001',
    ]);
  });

  test(
    'rejects invalid forwarded ports and hides raw process output',
    () async {
      for (final value in ['0', '65536', 'invalid']) {
        await expectLater(
          adb.forward(
            'adb',
            '',
            37219,
            run: (_, args) async => ProcessResult(
              1,
              0,
              args.first == 'devices' ? 'ABC\tdevice' : value,
              '',
            ),
          ),
          throwsException,
        );
      }
      await expectLater(
        adb.forward(
          'adb',
          '',
          37219,
          run: (_, args) async =>
              ProcessResult(1, 1, '', 'private-device-id unauthorized'),
        ),
        throwsA(
          predicate(
            (e) =>
                !e.toString().contains('private-device-id') &&
                e.toString().contains('授权'),
          ),
        ),
      );
    },
  );

  test('missing executable never surfaces a Dart ProcessException', () async {
    await expectLater(
      adb.forward('${root.path}/${adb.filename}', '', 37219),
      throwsA(
        predicate(
          (e) =>
              e.toString().contains('无法启动 ADB') &&
              !e.toString().contains('process_win'),
        ),
      ),
    );
  });

  test('HDC cleanup uses the same pair of ports and device', () async {
    final calls = <String>[];
    final link = await hdc.forward(
      'hdc',
      'target',
      1234,
      run: (_, args) async {
        calls.add(args.join(' '));
        return ProcessResult(1, 0, 'Forwardport result: OK', '');
      },
    );
    await link.close();
    expect(calls, [
      '-t target fport tcp:${link.port} tcp:1234',
      '-t target fport rm tcp:${link.port} tcp:1234',
    ]);
  });
}
