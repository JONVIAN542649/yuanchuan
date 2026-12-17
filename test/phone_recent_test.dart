import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/transfer_models.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/device_store.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/platform_gateway.dart';
import 'package:local_file_drop/services/recent_files.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path/path.dart' as p;

class _RecentGateway extends PlatformGateway {
  _RecentGateway(this.path);
  final String path;

  @override
  Future<List<Map<String, dynamic>>> recentDownloads() async => [
        {
          'path': path,
          'time': DateTime.now().millisecondsSinceEpoch,
          'size': 3
        },
      ];

  @override
  Future<bool> hasStorageAccess() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File file;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('yc_recent_');
    file = await File(p.join(dir.path, '文档.bin')).writeAsBytes([1, 2, 3]);
    // Windows CI may report the temporary directory through a path alias.
    file = File(await file.resolveSymbolicLinks());
  });
  tearDown(() => dir.delete(recursive: true));

  test('最新列表隐藏路径，拒绝伪造编号、重复编号和变动文件', () async {
    final selection = RecentSelection([
      (path: file.path, size: 3, time: DateTime.now()),
    ]);
    expect(selection.entries.single.containsKey('path'), isFalse);
    final id = selection.entries.single['id']! as String;
    await expectLater(selection.resolve([file.path]), throwsStateError);
    await expectLater(selection.resolve([id, id]), throwsStateError);
    expect((await selection.resolve([id])).single.path, file.path);
    await file.writeAsBytes([0]);
    await expectLater(selection.resolve([id]), throwsStateError);
  });

  test('支持非规范路径解析且拒绝符号链接文件', () async {
    final unnormalized = p.join(dir.path, '.', '文档.bin');
    final selection = RecentSelection([
      (path: unnormalized, size: 3, time: DateTime.now()),
    ]);
    final id = selection.entries.single['id']! as String;
    expect((await selection.resolve([id])).single.path,
        await file.resolveSymbolicLinks());
  });

  test('本机私网地址测试配对、反向端口更新、拒绝与最新取件', () async {
    final interfaces =
        await NetworkInterface.list(type: InternetAddressType.IPv4);
    final ip =
        interfaces.expand((i) => i.addresses).where(isPrivateLan).firstOrNull;
    if (ip == null) {
      markTestSkipped('当前环境没有私网地址');
      return;
    }
    final pc = await DeviceIdentity.generate('desktop');
    final phone = await DeviceIdentity.generate('phone');
    final peers = DeviceStore();
    await peers.addOrUpdate(
        TrustedDevice(id: pc.id, name: pc.name, publicKey: pc.publicKeyBase64));
    bool allow = false;
    DiscoveredDevice? learned;
    List<TransferItem>? selected;
    final host = TransferManager(
      identity: phone,
      gateway: _RecentGateway(file.path),
      deviceStore: peers,
      endpointFor: (_) => null,
      authorize: (h) async => h.deviceId == pc.id,
      onLanContact: (peer) => learned = peer,
      allowRecent: (_) async => allow,
      sendRecent: (peer, items) async {
        selected = items;
      },
    );
    await host.start(port: 0);
    addTearDown(host.close);
    final endpoint = DiscoveredDevice(
      device: TrustedDevice(
          id: phone.id, name: phone.name, publicKey: phone.publicKeyBase64),
      host: ip.address,
      port: host.serverPort!,
      lastSeen: DateTime.now(),
    );
    final client = TransferManager(
      identity: pc,
      gateway: PlatformGateway(),
      deviceStore: DeviceStore(),
      endpointFor: (_) => endpoint,
      authorize: (_) async => false,
    );
    await client.start(port: 0);
    addTearDown(client.close);
    await client.probeLan(endpoint);
    expect(learned?.port, client.serverPort);
    await expectLater(
        client.browseRecent(phone.id, (_, __) async => []), throwsStateError);
    expect(selected, isNull);
    allow = true;
    final count = await client.browseRecent(phone.id, (files, access) async {
      expect(access, isTrue);
      expect(files.single.name, '文档.bin');
      return [files.single.id];
    });
    expect(count, 1);
    expect(selected!.single.path, file.path);
  });

  test('「最新」始终允许按设备与公钥钉住并可全部取消', () async {
    final app = AppState();
    addTearDown(app.dispose);
    const peer = TrustedDevice(id: 'pc-1', name: 'PC', publicKey: 'pk-1');
    const rotated = TrustedDevice(id: 'pc-1', name: 'PC', publicKey: 'pk-2');
    await app.deviceStore.addOrUpdate(peer);

    expect(app.isRecentAlwaysAllowed(peer), isFalse);
    await app.setRecentAlwaysAllow(peer, true);
    expect(app.isRecentAlwaysAllowed(peer), isTrue);
    expect(app.recentAlwaysAllowedCount, 1);
    expect(app.isRecentAlwaysAllowed(rotated), isFalse);

    await app.clearRecentAlwaysAllow();
    expect(app.isRecentAlwaysAllowed(peer), isFalse);
    expect(app.recentAlwaysAllowedCount, 0);
  });
}
