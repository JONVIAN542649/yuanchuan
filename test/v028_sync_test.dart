import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:local_file_drop/services/transfer_manager.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:local_file_drop/models/transfer_models.dart';
import 'package:local_file_drop/pages/ai_assistant_page.dart';
import 'package:local_file_drop/services/any_config.dart';
import 'package:local_file_drop/services/any_harness.dart';
import 'package:local_file_drop/services/any_remote.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/goose_acp.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/secure_channel.dart';
import 'package:local_file_drop/theme/app_theme.dart';

const phone = AnyDeviceEnvelope(
    sourceDevice: 'android',
    deviceName: '手机甲',
    pcBridgeOnline: true,
    bridgeTargetName: 'PC');
AnyStreamLedger ledger() => AnyStreamLedger(
    sessionId: 'work-1',
    turnId: 'turn',
    envelope: phone,
    userText: '任务',
    capacity: 4);

class PhoneState extends AppState {
  @override
  List<DiscoveredDevice> onlineDevices = [];
  void online(bool value) {
    onlineDevices = value
        ? [
            DiscoveredDevice(
                device: deviceStore.devices.first,
                host: '192.168.1.2',
                port: 1000,
                lastSeen: DateTime.now())
          ]
        : [];
    notifyListeners();
  }
}

Future<(SecureChannel, SecureChannel)> pair() async {
  final pc = await DeviceIdentity.generate('PC');
  final mobile = await DeviceIdentity.generate('手机甲');
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final accepted = server.first.then((s) =>
      SecureChannel.accept(s, identity: pc, authorize: (_) async => true));
  final client = await SecureChannel.connect(
      await Socket.connect(server.address, server.port),
      identity: mobile,
      expectedDeviceId: pc.id);
  final host = await accepted;
  await server.close();
  addTearDown(() async {
    await client.close();
    await host.close();
  });
  return (client, host);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  test('环形缓存、增量回放、重复与乱序丢弃', () {
    final log = ledger(), rx = ledger();
    for (var i = 1; i <= 6; i++) {
      expect(log.record('text_delta', '字').eventSeq, i);
    }
    expect(log.replayAfter(0).map((e) => e.eventSeq), [3, 4, 5, 6]);
    final tail = log.replayAfter(4);
    expect(tail.length, 2);
    expect(rx.accept(tail.last), isTrue);
    expect(rx.accept(tail.last), isFalse);
    expect(rx.accept(tail.first), isFalse);
  });
  test('设备系统上下文与 JSON 往返', () {
    for (final env in [
      phone,
      const AnyDeviceEnvelope(
          sourceDevice: 'android', deviceName: '离线手机', pcBridgeOnline: false),
      const AnyDeviceEnvelope(
          sourceDevice: 'windows_pc', deviceName: 'PC', pcBridgeOnline: false)
    ]) {
      final copy = AnyDeviceEnvelope.fromJson(env.toJson());
      expect(copy.toJson(), env.toJson());
      expect(copy.toSystemContext(), contains(env.sourceDevice));
      expect(copy.toSystemContext(),
          contains(env.pcBridgeOnline ? '桥接在线' : '桥接离线'));
    }
  });
  test('加密回环透传信封、全流与 M7 三档审批', () async {
    final (client, host) = await pair();
    final approvals = <String>[], events = <AnyStreamEvent>[];
    final running = sendAnyTask(
        client, '任务', 'auto', AnyCancellation(), (_) {}, (_) {}, (s) async {
      approvals.add(s);
      return false;
    }, ledger: ledger(), onEvent: events.add);
    final first = await host.read();
    expect(first.header['source_device'], 'android');
    await serveAnyTask(host, first.header,
        (prompt, effort, token, delta, tool, ask) async {
      expect(token.envelope!.toJson(), phone.toJson());
      token.onThought!('考虑');
      tool('file_write');
      for (final mode in ['完全访问', '部分访问', '始终询问']) {
        final config = AnyConfigStore()..access = mode;
        for (final (name, args) in [
          ('file_read', {'path': 'a'}),
          ('file_write', {'path': r'C:\outside\a'}),
          ('pc_run_command', {'command': 'Remove-Item a'}),
          ('pc_run_command', {'command': 'winget uninstall app'})
        ]) {
          final question =
              GooseAcp.approvalRequest(name, args, config, r'C:\work');
          if (question != null) expect(await ask(question), isFalse);
        }
      }
      token.onToolResult!('拒绝');
      delta('结束');
      return '结束';
    });
    expect(await running, '结束');
    expect(approvals.length, 9);
    expect(approvals.where((s) => s.contains('uninstall')).length, 3);
    expect(approvals.where((s) => s.contains('Remove-Item')).length, 3);
    expect(events.map((e) => e.kind),
        ['thinking_delta', 'tool_call', 'tool_result', 'text_delta', 'done']);
    expect(events.map((e) => e.eventSeq), [1, 2, 3, 4, 5]);
    expect(events.every((e) => e.sourceDevice == 'android'), isTrue);
  });
  test('断线只补缺失事件，不重发任务', () async {
    final (client, host) = await pair();
    final (again, server) = await pair();
    final log = ledger();
    final output = StringBuffer();
    final answer = sendAnyTask(client, '任务', 'auto', AnyCancellation(),
        output.write, (_) {}, (_) async => false,
        ledger: ledger(), reconnect: () async => again);
    await host.read();
    await host.sendJson('anyText', log.record('text_delta', '甲').toJson());
    await host.close();
    log.record('text_delta', '乙');
    log.record('done', '甲乙');
    final request = await server.read();
    expect(request.type, 'anyTaskResume');
    expect(request.header['lastSeq'], 1);
    expect(request.header.containsKey('prompt'), isFalse);
    await resumeAnyTask(server, request.header, log);
    expect(await answer, '甲乙');
    expect(output.toString(), '甲乙');
  });
  test('已配对局域网 PC 推送、断流与重订阅补齐', () async {
    final ip = (await NetworkInterface.list(type: InternetAddressType.IPv4))
        .expand((i) => i.addresses)
        .where(isPrivateLan)
        .firstOrNull;
    if (ip == null) {
      markTestSkipped('需要局域网 IPv4');
      return;
    }
    final pc = await DeviceIdentity.generate('PC'),
        mobile = await DeviceIdentity.generate('手机');
    final a = AppState(), b = AppState();
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    DiscoveredDevice? endpoint;
    Future<TransferManager> manager(AppState app, DeviceIdentity self,
        DeviceIdentity other, String platform) async {
      await app.deviceStore.addOrUpdate(TrustedDevice(
          id: other.id,
          name: other.name,
          publicKey: other.publicKeyBase64,
          platform: platform));
      final manager = TransferManager(
          identity: self,
          gateway: app.gateway,
          deviceStore: app.deviceStore,
          endpointFor: (_) => endpoint,
          authorize: (hello) async =>
              hello.deviceId == other.id &&
              base64Encode(hello.publicKey) == other.publicKeyBase64);
      addTearDown(manager.close);
      return manager;
    }

    final host = await manager(a, pc, mobile, 'android'),
        client = await manager(b, mobile, pc, 'windows');
    await host.start(port: 0);
    endpoint = DiscoveredDevice(
        device: b.deviceStore.devices.first,
        host: ip.address,
        port: host.serverPort!,
        lastSeen: DateTime.now());
    final log = AnyStreamLedger(
        sessionId: 'work-local',
        turnId: 'turn-pc',
        userText: '你好',
        envelope: const AnyDeviceEnvelope(
            sourceDevice: 'windows_pc',
            deviceName: 'PC',
            pcBridgeOnline: false));
    host.publishWork(log);
    final seen = <int>[];
    final first = Completer<void>(), last = Completer<void>();
    void receive(Map<String, dynamic> frame) {
      if (frame['event_seq'] case final int seq) {
        seen.add(seq);
        if (seq == 1) first.complete();
        if (seq == 3) last.complete();
      }
    }

    log.record('text_delta', '甲');
    final initial = client.watchWork(pc.id, log.sessionId, receive);
    await first.future.timeout(const Duration(seconds: 5));
    client.stopMirror();
    await initial;
    log.record('text_delta', '乙');
    final resumed = client.watchWork(pc.id, log.sessionId, (frame) {
      receive(frame);
      if (frame['event_seq'] == 2) log.record('done', '甲乙');
    });
    await last.future.timeout(const Duration(seconds: 5));
    client.stopMirror();
    await resumed;
    expect(seen, [1, 2, 3]);
  }, skip: !Platform.isWindows);

  test('实时镜像保留用户消息、思考和工具进度，终态与历史按消息 ID 合并', () async {
    final app = AppState();
    addTearDown(app.dispose);
    await app.anySessions.load();
    final log = ledger();
    final start = {
      'sessionId': log.sessionId,
      'turnId': log.turnId,
      'timestampMs': log.startedMs,
      'userText': '任务'
    };
    app.mirrorFrame(start);
    app.mirrorFrame(log.record('thinking_delta', '思考').toJson());
    app.mirrorFrame(log.record('tool_call', '读取').toJson());
    app.mirrorFrame(log.record('tool_result', '完成').toJson());
    app.mirrorFrame(log.record('text_delta', '回复').toJson());
    expect(app.anyLive.value!.tools, ['读取', '完成']);
    expect(app.anyLive.value!.answer.toString(), '回复');
    final end = log.record('done', '回复').toJson()
      ..['timestampMs'] = log.startedMs + 1;
    app.mirrorFrame(end);
    app.mirrorFrame(start);
    app.mirrorFrame(end);
    await Future<void>.delayed(Duration.zero);
    expect(app.anyLive.value, isNull);
    final messages = app.anySessions.sessionById('work-1')!.messages;
    expect(messages.map((m) => m.content), ['任务', '回复']);
    expect(messages.last.thought, '思考');
  });

  testWidgets('手机自动桥接、离线回退与手动本机选择，无权限胶囊', (tester) async {
    final app = PhoneState();
    addTearDown(app.dispose);
    await app.anyConfig.load();
    await app.anySessions.load();
    await app.draftStore.load();
    await app.anyConfig.setWorkMode(true);
    await app.anySessions.createWorkSession();
    await app.deviceStore.addOrUpdate(const TrustedDevice(
        id: 'pc', name: 'PC', platform: 'windows', publicKey: 'key'));
    app.online(true);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: AiAssistantPage(appState: app, desktopLayout: false)));
    await tester.pumpAndSettle();
    expect(find.text('PC 已桥接'), findsOneWidget);
    expect(find.byTooltip('访问权限'), findsNothing);
    for (final mode in ['完全访问', '部分访问', '始终询问']) {
      expect(find.text(mode), findsNothing);
    }
    app.online(false);
    await tester.pumpAndSettle();
    expect(find.text('电脑已离线，切换为手机端能力'), findsOneWidget);
    app.online(true);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('执行设备'));
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getCenter(find.text('本机对话')));
    await tester.pumpAndSettle();
    app.online(false);
    app.online(true);
    await tester.pumpAndSettle();
    expect(find.text('PC 已桥接'), findsNothing);
  });
}
