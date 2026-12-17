import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/remote_desktop_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('RemoteDesktopService 默认 90 FPS / 1080P 且持久化和拒绝非法值', () async {
    SharedPreferences.setMockInitialValues({});
    final service = RemoteDesktopService.instance;
    await service.loadPrefs(force: true);
    expect(service.targetFps, 90);
    expect(service.targetHeight, 1080);
    expect(service.targetWidth, 1920);

    await service.setTargetFps(120);
    await service.setTargetHeight(720);
    await service.setLastDevice('dev-a');
    expect(service.targetFps, 120);
    expect(service.targetHeight, 720);
    expect(service.targetWidth, 1280);
    expect(service.lastDeviceId, 'dev-a');

    // 非法值应被忽略
    await service.setTargetFps(75);
    await service.setTargetHeight(480);
    expect(service.targetFps, 120);
    expect(service.targetHeight, 720);

    // 重新加载仍保持设置
    await service.loadPrefs(force: true);
    expect(service.targetFps, 120);
    expect(service.targetHeight, 720);
    expect(service.lastDeviceId, 'dev-a');
  });

  test('resolveDefaultDevice 优先运行中 > 手动 > 上次在线 > 首个在线 > 上次离线 > 首个已配对', () {
    const empty = <({String id, bool online})>[];
    expect(RemoteDesktopService.resolveDefaultDevice(devices: empty), isNull);

    const mixed = [
      (id: 'off1', online: false),
      (id: 'on1', online: true),
      (id: 'on2', online: true),
    ];

    expect(
      RemoteDesktopService.resolveDefaultDevice(
        devices: mixed,
        runningDeviceId: 'off1',
        manualSelection: 'on2',
        lastDeviceId: 'on1',
      ),
      'off1',
    );
    expect(
      RemoteDesktopService.resolveDefaultDevice(
        devices: mixed,
        manualSelection: 'on2',
        lastDeviceId: 'on1',
      ),
      'on2',
    );
    expect(
      RemoteDesktopService.resolveDefaultDevice(
        devices: mixed,
        lastDeviceId: 'on2',
      ),
      'on2',
    );
    // 上次设备离线时优先选在线设备
    expect(
      RemoteDesktopService.resolveDefaultDevice(
        devices: mixed,
        lastDeviceId: 'off1',
      ),
      'on1',
    );
    expect(
      RemoteDesktopService.resolveDefaultDevice(devices: mixed),
      'on1',
    );

    const allOffline = [
      (id: 'off1', online: false),
      (id: 'off2', online: false),
    ];
    expect(
      RemoteDesktopService.resolveDefaultDevice(
        devices: allOffline,
        lastDeviceId: 'off2',
      ),
      'off2',
    );
    expect(
      RemoteDesktopService.resolveDefaultDevice(devices: allOffline),
      'off1',
    );
  });
}
