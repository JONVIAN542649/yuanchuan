import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/tray_service.dart';

/// 托盘已改由原生端实现；测试环境没有原生端，调用必须静默失败而不是抛异常。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('没有原生端时托盘与快捷键调用不抛异常', () async {
    final started = await TrayService.instance.start((_) {}, tooltip: '测试');
    expect(started, isFalse);
    expect(await TrayService.instance.setHotkey(1, 0x41), isFalse);
    await TrayService.instance.stop();
  });
}
