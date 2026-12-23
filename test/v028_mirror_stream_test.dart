// T-SYNC-02：跨端镜像 live 流实时渲染对齐本端（Fade-Blur + 思考/工具完整显示）
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/pages/ai_assistant_page.dart';
import 'package:local_file_drop/pages/streaming_text.dart';
import 'package:local_file_drop/services/any_remote.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:local_file_drop/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _fadeFullText(StreamingFadeText w) =>
    '${w.prefix}${w.chunks.map((c) => c.text).join()}';

Future<AppState> _createWorkAppState() async {
  final app = AppState();
  final identity = await DeviceIdentity.generate('测试镜像机');
  app.identityService.identity = identity;
  final scheduleStore = ScheduleStore(localDeviceId: identity.id);
  await scheduleStore.load();
  await app.pluginRegistry.load();
  await app.anyConfig.load();
  await app.anyConfig.setWorkMode(true);
  await app.anySessions.load();
  await app.draftStore.load();
  final manager = TransferManager(
    identity: identity,
    gateway: app.gateway,
    deviceStore: app.deviceStore,
    endpointFor: (_) => null,
    authorize: (_) async => false,
    readSchedule: (_) => scheduleStore.payload(),
    applySchedule: (peer, data) => scheduleStore.merge(peer, data),
  );
  final chatStore = ChatStore(transferManager: manager);
  await chatStore.load();
  app.attachTestStores(
    transferManager: manager,
    chatStore: chatStore,
    scheduleStore: scheduleStore,
  );
  await app.anySessions.createWorkSession();
  return app;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets('跨端镜像实时显示思考、工具与 StreamingFadeText 正文，落库后不重复无 JSON',
      timeout: const Timeout(Duration(seconds: 30)), (tester) async {
    final app = await _createWorkAppState();
    addTearDown(app.dispose);
    tester.view.physicalSize = const Size(400, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(Brightness.dark),
      home: AiAssistantPage(appState: app, desktopLayout: false),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(StreamingFadeText), findsNothing);

    const envelope = AnyDeviceEnvelope(
      sourceDevice: 'windows_pc',
      deviceName: '电脑乙',
      pcBridgeOnline: false,
    );
    final log = AnyStreamLedger(
      sessionId: 'work-mirror-live-1',
      turnId: 'turn-m1',
      envelope: envelope,
      userText: '镜像任务',
      capacity: 128,
    );

    // 1. 对端发起新一轮：用户消息落库并触发本页跟随切到该会话。
    app.mirrorFrame({
      'sessionId': log.sessionId,
      'turnId': log.turnId,
      'timestampMs': log.startedMs,
      'userText': log.userText,
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('镜像任务'), findsOneWidget);
    expect(app.anyLive.value?.turnId, log.turnId);

    // 2. 多段 thinking_delta：实时累积并直接显示思考正文。
    app.mirrorFrame(log.record('thinking_delta', '先分析上下文，').toJson());
    await tester.pump();
    expect(find.text('先分析上下文，'), findsOneWidget);

    app.mirrorFrame(log.record('thinking_delta', '准备读取文件。').toJson());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('先分析上下文，准备读取文件。'), findsOneWidget);
    expect(app.anyLive.value?.thought.toString(), '先分析上下文，准备读取文件。');
    expect(tester.takeException(), isNull);

    // 3. 工具调用与工具结果卡片实时展示。
    app.mirrorFrame(log.record('tool_call', 'read_file: notes.txt').toJson());
    await tester.pump();
    app.mirrorFrame(log.record('tool_result', '已读取 notes.txt').toJson());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('read_file: notes.txt'), findsOneWidget);
    expect(find.text('已读取 notes.txt'), findsOneWidget);

    // 4. 正文 delta 走 StreamingFadeText（160ms Fade-Blur），而非纯 Text。
    app.mirrorFrame(log.record('text_delta', '第一段正文，').toJson());
    await tester.pump();
    expect(find.byType(StreamingFadeText), findsOneWidget);
    var fade = tester.widget<StreamingFadeText>(
      find.byType(StreamingFadeText),
    );
    expect(fade.active, isTrue);
    expect(_fadeFullText(fade), '第一段正文，');
    final firstChunkIds = fade.chunks.map((c) => c.id).toList();

    // 追加第二段：旧文本不重复闪动（已有 chunk 保持原 id / 进入 prefix），仅增量入 chunk。
    app.mirrorFrame(log.record('text_delta', '第二段正文。').toJson());
    await tester.pump();
    fade = tester.widget<StreamingFadeText>(find.byType(StreamingFadeText));
    expect(_fadeFullText(fade), '第一段正文，第二段正文。');
    final currentIds = fade.chunks.map((c) => c.id).toList();
    for (final id in firstChunkIds) {
      expect(currentIds.contains(id) || fade.prefix.contains('第一段正文，'), isTrue);
    }

    // 连续小段推送触发 prefix 压缩：旧片段收敛进稳定 prefix，chunks 保持有界。
    var expected = '第一段正文，第二段正文。';
    const totalPieces = 20;
    for (var i = 0; i < totalPieces; i++) {
      const piece = '新';
      expected += piece;
      app.mirrorFrame(log.record('text_delta', piece).toJson());
      await tester.pump();
    }
    fade = tester.widget<StreamingFadeText>(find.byType(StreamingFadeText));
    expect(fade.prefix, isNotEmpty);
    expect(fade.chunks.length, lessThan(totalPieces));
    expect(_fadeFullText(fade), expected);

    // 5. quick_replies 协议块（含半包流式阶段）不泄漏进正文。
    app.mirrorFrame(
      log
          .record('text_delta', '  <quick_replies>{"prompt":"选时间",')
          .toJson(),
    );
    await tester.pump();
    fade = tester.widget<StreamingFadeText>(find.byType(StreamingFadeText));
    expect(_fadeFullText(fade), expected);
    expect(_fadeFullText(fade), isNot(contains('quick_replies')));

    app.mirrorFrame(
      log
          .record(
            'text_delta',
            '"options":[{"id":"a","label":"明早","value":"明早","kind":"time"}]}'
            '</quick_replies>',
          )
          .toJson(),
    );
    await tester.pump();
    fade = tester.widget<StreamingFadeText>(find.byType(StreamingFadeText));
    expect(_fadeFullText(fade), expected);
    expect(find.textContaining('quick_replies'), findsNothing);
    expect(tester.takeException(), isNull);

    // 6. done 落库：镜像块隐藏、历史气泡完整展示 cleanText、不重复、思考完整保留。
    final doneFrame = log.record('done', expected).toJson()
      ..['timestampMs'] = log.startedMs + 1000;
    app.mirrorFrame(doneFrame);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(app.anyLive.value, isNull);
    expect(find.byType(StreamingFadeText), findsNothing);
    expect(find.text(expected), findsOneWidget);
    expect(find.textContaining('quick_replies'), findsNothing);
    expect(find.textContaining('"options"'), findsNothing);
    expect(find.text('明早'), findsOneWidget);

    final messages = app.anySessions.sessionById(log.sessionId)!.messages;
    expect(messages, hasLength(2));
    expect(messages[0].role, 'user');
    expect(messages[1].id, 'a-${log.turnId}');
    expect(messages[1].thought, '先分析上下文，准备读取文件。');
    expect(find.text('read_file: notes.txt'), findsNothing);

    // 历史思考卡片可手动展开查看完整思考，不丢内容。
    await tester.tap(find.textContaining('思考过程'));
    await tester.pumpAndSettle();
    expect(find.text('先分析上下文，准备读取文件。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换会话与新轮次重置镜像 chunk 缓存，不串会话残留',
      timeout: const Timeout(Duration(seconds: 30)), (tester) async {
    final app = await _createWorkAppState();
    addTearDown(app.dispose);
    tester.view.physicalSize = const Size(400, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(Brightness.dark),
      home: AiAssistantPage(appState: app, desktopLayout: false),
    ));
    await tester.pumpAndSettle();

    const envelope = AnyDeviceEnvelope(
      sourceDevice: 'windows_pc',
      deviceName: '电脑乙',
      pcBridgeOnline: false,
    );
    final logA = AnyStreamLedger(
      sessionId: 'work-mirror-a',
      turnId: 'turn-a',
      envelope: envelope,
      userText: '会话A任务',
      capacity: 64,
    );
    app.mirrorFrame({
      'sessionId': logA.sessionId,
      'turnId': logA.turnId,
      'timestampMs': logA.startedMs,
      'userText': logA.userText,
    });
    app.mirrorFrame(logA.record('text_delta', '会话A的专属正文').toJson());
    await tester.pump();
    var fade = tester.widget<StreamingFadeText>(find.byType(StreamingFadeText));
    expect(_fadeFullText(fade), '会话A的专属正文');

    // 对端切换到另一个会话开始新轮次：本端跟随切换并清空旧会话 chunk/prefix。
    final logB = AnyStreamLedger(
      sessionId: 'work-mirror-b',
      turnId: 'turn-b',
      envelope: envelope,
      userText: '会话B任务',
      capacity: 64,
    );
    app.mirrorFrame({
      'sessionId': logB.sessionId,
      'turnId': logB.turnId,
      'timestampMs': logB.startedMs + 2000,
      'userText': logB.userText,
    });
    app.mirrorFrame(logB.record('text_delta', '会话B新正文').toJson());
    await tester.pump();

    expect(find.text('会话B任务'), findsOneWidget);
    expect(find.byType(StreamingFadeText), findsOneWidget);
    fade = tester.widget<StreamingFadeText>(find.byType(StreamingFadeText));
    expect(fade.prefix, isEmpty);
    expect(_fadeFullText(fade), '会话B新正文');
    expect(_fadeFullText(fade), isNot(contains('会话A')));

    // 结束会话 B 后再在同会话开新一轮，同样不携带上一轮缓存。
    final doneB = logB.record('done', '会话B新正文').toJson()
      ..['timestampMs'] = logB.startedMs + 3000;
    app.mirrorFrame(doneB);
    await tester.pumpAndSettle();
    expect(find.byType(StreamingFadeText), findsNothing);

    final logB2 = AnyStreamLedger(
      sessionId: 'work-mirror-b',
      turnId: 'turn-b2',
      envelope: envelope,
      userText: '会话B第二轮',
      capacity: 64,
    );
    app.mirrorFrame({
      'sessionId': logB2.sessionId,
      'turnId': logB2.turnId,
      'timestampMs': logB2.startedMs + 5000,
      'userText': logB2.userText,
    });
    app.mirrorFrame(logB2.record('text_delta', '第二轮开头').toJson());
    await tester.pump();
    fade = tester.widget<StreamingFadeText>(find.byType(StreamingFadeText));
    expect(fade.prefix, isEmpty);
    expect(_fadeFullText(fade), '第二轮开头');
    expect(tester.takeException(), isNull);
  });
}
