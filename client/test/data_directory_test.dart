import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flowlens/gateway.dart';
import 'package:flowlens/main.dart';

class _Storage extends Gateway {
  _Storage({bool paired = false, this.env = false})
    : super(
        Uri.parse('http://127.0.0.1:1'),
        'test',
        pin: paired ? 'paired' : '',
      );
  final bool env;
  final calls = <Json>[];
  int reads = 0;
  @override
  Future<dynamic> read(
    String path, {
    String method = 'GET',
    Object? body,
  }) async {
    expect(path, '/flowlens/data-directory');
    if (method == 'POST') calls.add(body as Json);
    reads++;
    return <String, dynamic>{
      'current': r'C:\AppData\FlowLens',
      'default': r'C:\AppData\FlowLens',
      'scoop': r'D:\tools\scoop\persist\flowlens\userdata',
      'environment': env,
      if (calls.isNotEmpty && calls.last['action'] != 'cancel')
        'pending': calls.last['path'],
    };
  }
}

void main() {
  Future<void> render(WidgetTester t, _Storage g) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(410, 950);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(() => g.client.close(force: true));
    await t.pumpWidget(MaterialApp(home: DataDirectoryPage(gateway: g)));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String label) async {
    await t.ensureVisible(find.text(label));
    await t.tap(find.text(label));
    await t.pumpAndSettle();
  }

  testWidgets('Scoop copy is explicit and can be cancelled', (t) async {
    final g = _Storage();
    await render(t, g);
    await tap(t, '填入 Scoop 持久化目录');
    await tap(t, '复制到空目录并切换');
    expect(g.calls, isEmpty);
    await tap(t, '确认切换');
    expect(g.calls.single, {
      'action': 'copy',
      'confirm': true,
      'path': r'D:\tools\scoop\persist\flowlens\userdata',
    });
    await tap(t, '取消切换');
    expect(g.calls.last['action'], 'cancel');
    expect(find.text('取消切换'), findsNothing);
  });
  testWidgets(
    'Data locations remain local and environment overrides are read only',
    (t) async {
      final g = _Storage(paired: true);
      await render(t, g);
      expect(g.reads, 0);
      expect(find.byType(TextField), findsNothing);
      await t.pumpWidget(const SizedBox());
      final fixed = _Storage(env: true);
      await render(t, fixed);
      expect(fixed.reads, 1);
      expect(find.textContaining('FLOWLENS_DATA_DIR'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    },
  );
}
