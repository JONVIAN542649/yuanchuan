import 'package:local_file_drop/services/any_session_store.dart';
import 'package:local_file_drop/services/any_remote.dart';
import 'package:local_file_drop/services/any_harness.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/transfer_models.dart';
import 'package:local_file_drop/services/device_store.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/platform_gateway.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

const _androidSample = '''课程名,星期,开始时间,结束时间,教室
移动开发,周一,08:00,09:40,信息楼-301
编译原理,周三,10:00,11:40,计算机楼-208
''';

const _windowsUpdate = '''课程名,星期,开始时间,结束时间,教室
操作系统,周二,14:00,15:40,计算机楼-101
计算机网络,周四,08:00,09:40,计算机楼-305
数据库系统,周五,16:00,17:40,计算机楼-402
''';

const _offlineEdit = '''课程名,星期,开始时间,结束时间,教室
离线补传课,周六,09:00,10:30,教三-105
''';

const _conflictFromA = '''课程名,星期,开始时间,结束时间,教室
A 离线修改版,周一,08:00,09:40,A-101
''';

const _conflictFromB = '''课程名,星期,开始时间,结束时间,教室
B 离线修改版,周二,10:00,11:40,B-202
B 的第二门课,周四,14:00,15:40,B-303
''';

class _SyncGateway extends PlatformGateway {
  _SyncGateway(this.root);
  final Directory root;

  @override
  Future<Directory> receiveDirectory() async {
    final dir = Directory(p.join(root.path, 'receiver'));
    await dir.create(recursive: true);
    await Directory(p.join(dir.path, '.incoming')).create(recursive: true);
    return dir;
  }
}

/// 模拟 AppState 的同步包装：成功后标记该对端已拿到当前版本。
Future<bool> _sync(
  TransferManager manager,
  ScheduleStore store,
  String peerId,
) async {
  final ok = await manager.syncSchedule(peerId);
  if (ok) await store.markSynced(peerId);
  return ok;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('课表通过已配对加密直连双向同步：离线待同步、重连补传、冲突说明、空数据保护', () async {
    final ip = (await NetworkInterface.list(type: InternetAddressType.IPv4))
        .expand((i) => i.addresses)
        .where(isPrivateLan)
        .firstOrNull;
    if (ip == null) {
      markTestSkipped('本机没有私网 IPv4 接口，无法跑真实加密连接同步');
      return;
    }
    SharedPreferences.setMockInitialValues({});
    final temp =
        await Directory.systemTemp.createTemp('yuanchuan_schedule_sync_test');

    // A 扮演 Windows，B 扮演 Android，C 扮演全新空设备。
    final idA = await DeviceIdentity.generate('Test-Windows');
    final idB = await DeviceIdentity.generate('Test-Android');
    final idC = await DeviceIdentity.generate('Test-Fresh');
    final keys = {
      idA.id: idA.publicKeyBase64,
      idB.id: idB.publicKeyBase64,
      idC.id: idC.publicKeyBase64,
    };

    final deviceStoreA = DeviceStore();
    final deviceStoreB = DeviceStore();
    final deviceStoreC = DeviceStore();
    await deviceStoreA.addOrUpdate(TrustedDevice(
        id: idB.id,
        name: idB.name,
        publicKey: idB.publicKeyBase64,
        platform: 'android'));
    await deviceStoreA.addOrUpdate(TrustedDevice(
        id: idC.id,
        name: idC.name,
        publicKey: idC.publicKeyBase64,
        platform: 'android'));
    await deviceStoreB.addOrUpdate(TrustedDevice(
        id: idA.id,
        name: idA.name,
        publicKey: idA.publicKeyBase64,
        platform: 'windows'));
    await deviceStoreC.addOrUpdate(TrustedDevice(
        id: idA.id,
        name: idA.name,
        publicKey: idA.publicKeyBase64,
        platform: 'windows'));

    final storeA = ScheduleStore(localDeviceId: idA.id);
    final storeB = ScheduleStore(localDeviceId: idB.id);
    final storeC = ScheduleStore(localDeviceId: idC.id);

    DiscoveredDevice? endpointForA; // A → B（可能为 null 模拟离线）
    DiscoveredDevice? endpointForB; // B → A
    DiscoveredDevice? endpointForC; // C → A

    final chatA = AnySessionStore(), chatB = AnySessionStore();
    final managerA = TransferManager(
      assistantHistory: chatA,
      onAnyTask: (channel, data) => serveAnyTask(channel, data,
          (prompt, effort, token, delta, tool, ask) async {
        token.onThought?.call('处理中');
        tool('file_read');
        final ok = await ask('读取示例？');
        delta(ok ? '已许可' : '已拒绝');
        return '结束';
      }),
      identity: idA,
      gateway: _SyncGateway(Directory(p.join(temp.path, 'a'))),
      deviceStore: deviceStoreA,
      endpointFor: (_) => endpointForA,
      authorize: (hello) async =>
          hello.deviceId != idA.id &&
          keys[hello.deviceId] == base64Encode(hello.publicKey),
      readSchedule: (_) => storeA.payload(),
      applySchedule: (peer, data) => storeA.merge(peer, data),
    );
    await managerA.start(port: 0);
    final managerB = TransferManager(
      assistantHistory: chatB,
      identity: idB,
      gateway: _SyncGateway(Directory(p.join(temp.path, 'b'))),
      deviceStore: deviceStoreB,
      endpointFor: (_) => endpointForB,
      authorize: (hello) async =>
          keys[hello.deviceId] == base64Encode(hello.publicKey) &&
          hello.deviceId == idA.id,
      readSchedule: (_) => storeB.payload(),
      applySchedule: (peer, data) => storeB.merge(peer, data),
    );
    await managerB.start(port: 0);
    final managerC = TransferManager(
      identity: idC,
      gateway: _SyncGateway(Directory(p.join(temp.path, 'c'))),
      deviceStore: deviceStoreC,
      endpointFor: (_) => endpointForC,
      authorize: (hello) async => false,
      readSchedule: (_) => storeC.payload(),
      applySchedule: (peer, data) => storeC.merge(peer, data),
    );
    await managerC.start(port: 0);

    DiscoveredDevice endpoint(DeviceIdentity target, int port,
            {String platform = 'android'}) =>
        DiscoveredDevice(
          device: TrustedDevice(
              id: target.id,
              name: target.name,
              publicKey: target.publicKeyBase64,
              platform: platform),
          host: ip.address,
          port: port,
          lastSeen: DateTime.now(),
        );
    final aToB = endpoint(idB, managerB.serverPort!);
    final bToA = endpoint(idA, managerA.serverPort!, platform: 'windows');
    final cToA = endpoint(idA, managerA.serverPort!, platform: 'windows');
    endpointForA = aToB;
    endpointForB = bToA;
    endpointForC = cToA;

    addTearDown(() async {
      await managerA.close();
      await managerB.close();
      await managerC.close();
      storeA.dispose();
      storeB.dispose();
      storeC.dispose();
      for (var attempt = 0; attempt < 5; attempt++) {
        try {
          if (await temp.exists()) await temp.delete(recursive: true);
          return;
        } catch (_) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    });

    final route = await managerB.openAnyChannel(idA.id);
    final events = <String>[];
    final answer = await sendAnyTask(
        route!,
        '测试',
        'medium',
        AnyCancellation()..onThought = events.add,
        events.add,
        events.add, (s) async {
      events.add(s);
      return false;
    });
    expect(answer, '已拒绝');
    expect(events, ['处理中', 'file_read', '读取示例？', '已拒绝']);
    expect(await managerA.openAnyChannel(idB.id), isNull);
    final work = await chatA.createWorkSession();
    final sentAt = DateTime.now();
    await chatA.appendMessage(
        work.id,
        AnyChatMessage(
            id: 'private',
            role: 'user',
            content: 'local only',
            timestamp: sentAt));
    await chatA.appendMessage(
        AnySessionStore.assistantId,
        AnyChatMessage(
            id: 'request',
            role: 'user',
            content: 'a' * 300000,
            timestamp: sentAt));
    await chatB.appendMessage(
        AnySessionStore.assistantId,
        AnyChatMessage(
            id: 'reply',
            role: 'assistant',
            content: 'ok',
            timestamp: sentAt.add(const Duration(seconds: 1))));
    expect(await managerA.syncAssistantHistory(idB.id), isTrue);
    expect(
        chatA.assistantSession.messages.map((m) => m.id), ['request', 'reply']);
    expect(chatB.assistantSession.messages.first.content.length, 300000);
    expect(chatB.workSessions, isEmpty);
    expect(await managerB.syncAssistantHistory(idA.id), isTrue);
    expect(chatB.assistantSession.messages, hasLength(2));
    await chatB.rewind(AnySessionStore.assistantId, 'request');
    expect(await managerB.syncAssistantHistory(idA.id), isTrue);
    expect(chatA.assistantSession.messages, isEmpty);
    expect(chatA.workSessions.single.messages.single.content, 'local only');
    if (Platform.isWindows) {
      final current = await chatB.createWorkSession();
      expect(await managerB.syncWork(idA.id, current.id), true);
      expect(chatB.sessionById(work.id)!.messages, isEmpty);
      await chatB.appendMessage(
          work.id,
          AnyChatMessage(
              id: 'mobile',
              role: 'user',
              content: 'phone',
              timestamp: sentAt.add(const Duration(seconds: 1))));
      expect(await managerB.syncWork(idA.id, work.id), true);
      for (final store in [chatA, chatB]) {
        expect(store.sessionById(work.id)!.messages.map((m) => m.id),
            ['private', 'mobile']);
        expect(store.assistantSession.messages, isEmpty);
      }
      expect(await managerB.syncWork(idA.id, work.id), false);
      expect(
          await managerB.syncWork(idA.id, AnySessionStore.assistantId), isNull);
    }
    // ── 1. Android（B）导入 → Windows（A）同步查看 ──
    await storeB.importText(_androidSample);
    expect(storeB.courses.map((c) => c.name).toList(), ['移动开发', '编译原理']);
    expect(storeA.isEmpty, isTrue);
    expect(await _sync(managerB, storeB, idA.id), isTrue);
    expect(storeA.courses.map((c) => c.name).toList(), ['移动开发', '编译原理']);
    expect(storeA.revision, storeB.revision);
    expect(storeA.isSyncedWith(idB.id), isTrue);
    expect(storeB.isSyncedWith(idA.id), isTrue);
    expect(storeA.lastMergeNote, contains('已同步对端课表'));

    // ── 2. Windows（A）改课表 → Android（B）同步查看 ──
    await storeA.importText(_windowsUpdate);
    expect(storeA.isSyncedWith(idB.id), isFalse, reason: '导入后应变成待同步');
    expect(await _sync(managerA, storeA, idB.id), isTrue);
    expect(
        storeB.courses.map((c) => c.name).toList(), ['操作系统', '计算机网络', '数据库系统']);
    expect(storeB.revision, storeA.revision);
    expect(storeB.isSyncedWith(idA.id), isTrue);
    expect(storeB.lastMergeNote, contains('已用对端课表覆盖本地'));

    // ── 3. B 离线：A 导入后待同步，B 保留旧课表可离线看，重连补传 ──
    endpointForA = null; // 从 A 看 B 已离线（无法建连）
    await storeA.importText(_offlineEdit);
    expect(storeA.courses.single.name, '离线补传课');
    expect(storeA.isSyncedWith(idB.id), isFalse, reason: '对端离线应保持待同步');
    expect(await _sync(managerA, storeA, idB.id), isFalse);
    expect(storeA.isSyncedWith(idB.id), isFalse);
    // B 本地仍是上一次已同步的内容，没被空数据或离线影响。
    expect(
        storeB.courses.map((c) => c.name).toList(), ['操作系统', '计算机网络', '数据库系统']);

    // 重连：再次同步即可补传。
    endpointForA = aToB;
    expect(await _sync(managerA, storeA, idB.id), isTrue);
    expect(storeB.courses.single.name, '离线补传课');
    expect(storeB.revision, storeA.revision);
    expect(storeB.isSyncedWith(idA.id), isTrue);

    // ── 4. 冲突：两端离线期间各自修改，重连后较新的一份胜出且有说明 ──
    endpointForA = null;
    endpointForB = null;
    await storeA.importText(_conflictFromA);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await storeB.importText(_conflictFromB);
    expect(storeA.revision.compareTo(storeB.revision), lessThan(0));
    // 让较旧的一方（A）先发起同步，验证它不会把新数据盖回去。
    endpointForA = aToB;
    expect(await _sync(managerA, storeA, idB.id), isTrue);
    expect(storeA.courses.map((c) => c.name).toList(), ['B 离线修改版', 'B 的第二门课']);
    expect(storeA.revision, storeB.revision);
    expect(storeA.lastMergeNote, contains('对端'));
    expect(storeB.courses.map((c) => c.name).toList(), ['B 离线修改版', 'B 的第二门课']);
    expect(storeB.isSyncedWith(idA.id), isTrue);

    // ── 5. 全新空设备（C）先发起：空数据不会覆盖 A，反而从 A 拉取课表 ──
    final before = storeA.courses.map((c) => c.toJson()).toList();
    final beforeRevision = storeA.revision;
    expect(await _sync(managerC, storeC, idA.id), isTrue);
    expect(storeA.courses.map((c) => c.toJson()).toList(), before);
    expect(storeA.revision, beforeRevision);
    expect(storeC.courses.map((c) => c.name).toList(), ['B 离线修改版', 'B 的第二门课']);
    expect(storeC.revision, storeA.revision);
    expect(storeC.isSyncedWith(idA.id), isTrue);

    await storeA.importText(
        '''{"semester":{"name":"测试","startMonday":"2026-08-31","totalWeeks":20},"courses":[{"name":"周次测试","weekday":5,"start":510,"end":605,"weeks":[17]}],"practices":["实训"]}''');
    expect(await _sync(managerA, storeA, idB.id), isTrue);
    expect(storeB.semester?.startMonday, DateTime(2026, 8, 31));
    expect(storeB.practices, ['实训']);
    expect(storeB.courses.single.weeks, [17]);

    // ── 6. 离线查看：同步结果都在各自本地存储里，网络端点撤掉也照样读 ──
    endpointForA = null;
    endpointForB = null;
    endpointForC = null;
    expect(storeA.courses, isNotEmpty);
    expect(storeB.courses, isNotEmpty);
    expect(storeC.courses, isNotEmpty);
  });
}
