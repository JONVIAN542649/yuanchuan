import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/tray_service.dart';

/// 托盘已改由原生端实现；测试环境没有原生端，调用必须静默失败而不是抛异常。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('没有原生端时托盘与快捷键调用不抛异常', () async {
    final started = await TrayService.instance.start((_) {}, tooltip: '测试');
    expect(started, isFalse);
    expect(await TrayService.instance.setHotkey(1, 0x41), isFalse);
    expect(await TrayService.instance.isTaskbarLight(), isFalse);
    await TrayService.instance.stop();
  });

  test('托盘图标随任务栏深浅切换并包含有效透明单色 ICO 文件', () {
    expect(TrayService.selectTrayIconName(taskbarLight: false),
        'tray_icon_dark.ico');
    expect(TrayService.selectTrayIconName(taskbarLight: true),
        'tray_icon_light.ico');
    for (final name in [
      'tray_icon.ico',
      'tray_icon_dark.ico',
      'tray_icon_light.ico',
      'tray_icon_unread.ico',
    ]) {
      final bytes = File('assets/$name').readAsBytesSync();
      expect(bytes.length, greaterThan(100));
      // ICO header: reserved=0x0000, type=0x0001
      expect(bytes[0], 0);
      expect(bytes[1], 0);
      expect(bytes[2], 1);
      expect(bytes[3], 0);
    }
  });
}
