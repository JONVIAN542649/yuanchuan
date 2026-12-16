// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/pages/netdisk_page.dart';
import 'package:local_file_drop/services/netdisk/common.dart';
import 'package:local_file_drop/services/netdisk/downloader.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Files implements NetdiskProvider {
  _Files(this.platform);
  @override
  final NetdiskPlatform platform;
  @override
  Future<List<NetdiskFile>> listTemp([String dirId = '']) async {
    if (platform == NetdiskPlatform.baidu) {
      throw NetdiskException('需要验证（errno=9013）');
    }
    if (platform == NetdiskPlatform.xunlei || dirId.isNotEmpty) return [];
    return const [
      NetdiskFile(id: 'tmp', name: netdiskTempDir, size: 0, isDir: true),
      NetdiskFile(id: 'doc', name: '根目录文件', size: 6, isDir: false),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('空临时目录不会遮掉根目录文件，账号异常和空目录提供网页入口', (tester) async {
    tester.view.physicalSize = const Size(1120, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final dl = NetdiskDownloader.instance;
    final original = Map.of(dl.providers);
    addTearDown(() {
      dl.providers.addAll(original);
      dl.tasks.clear();
    });
    for (final platform in NetdiskPlatform.values) {
      dl.providers[platform] = _Files(platform);
    }
    dl.tasks.add(NdTask(
      session: ShareSession(
          platform: NetdiskPlatform.baidu, shareId: 'demo', token: ''),
      file: const NetdiskFile(id: '1', name: '示例.zip', size: 1, isDir: false),
      savePath: 'demo.zip',
    )
      ..state = NdTaskState.failed
      ..error = '需要验证（errno=9013）');
    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: NetdiskPage())));
    await tester.pumpAndSettle();
    expect(find.text('去网页验证'), findsOneWidget);
    expect(find.byTooltip('重试'), findsOneWidget);
    await tester.tap(find.text('清理网盘'));
    await tester.pumpAndSettle();
    expect(find.text('根目录文件'), findsOneWidget);
    await tester.tap(find.text('百度网盘'));
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.text('去网页验证')),
        findsOneWidget);
    await tester.tap(find.text('迅雷云盘'));
    await tester.pumpAndSettle();
    expect(find.text('网盘根目录未显示文件'), findsOneWidget);
    expect(find.text('打开网页版查看'), findsOneWidget);
  });
}
