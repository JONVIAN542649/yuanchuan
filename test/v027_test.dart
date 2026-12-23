import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/schedule_models.dart';
import 'package:local_file_drop/pages/ai_assistant_page.dart';
import 'package:local_file_drop/pages/schedule_page.dart';
import 'package:local_file_drop/pages/streaming_text.dart';
import 'package:local_file_drop/services/any_config.dart';
import 'package:local_file_drop/services/any_gui.dart';
import 'package:local_file_drop/services/any_harness.dart';
import 'package:local_file_drop/services/any_mcp.dart';
import 'package:local_file_drop/services/any_remote.dart';
import 'package:local_file_drop/services/any_sandbox.dart';
import 'package:local_file_drop/services/any_security.dart';
import 'package:local_file_drop/services/any_session_store.dart';
import 'package:local_file_drop/services/any_vision.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/phone_rpc.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:local_file_drop/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    AnyGuiAutomation.emergencyStop = false;
  });

  group('M1 Bug 1: Schedule schema migration & 3-element lock', () {
    test('schemaVersion migration strips dirty placeholders and dedupes',
        () async {
      SharedPreferences.setMockInitialValues({
        'local_file_drop.schedule.courses': jsonEncode([
          {
            'name': '高等数学',
            'weekday': 1,
            'start': 510,
            'end': 605,
            'room': '—',
            'teacher': '考试',
            'weeks': [1, 2, 3],
          },
          {
            'name': '高等数学',
            'weekday': 1,
            'start': 510,
            'end': 605,
            'room': '莲4-112',
            'teacher': '张三',
            'weeks': [1, 2, 3],
          },
        ]),
      });
      final store = ScheduleStore(localDeviceId: 'dev-a');
      await store.load();
      expect(store.schemaMigrated, isTrue);
      expect(store.courses.length, 1);
      expect(store.courses.first.teacher, '张三');
      expect(store.courses.first.room, '莲4-112');
    });

    test('remote merge preserves non-empty teacher/room when peer sends blank',
        () async {
      final store = ScheduleStore(localDeviceId: 'dev-a');
      await store.load();
      await store.seedCourses([
        ScheduleCourse(
          name: '大学物理',
          weekday: 2,
          start: 510,
          end: 605,
          room: '莲4-205',
          teacher: '谢莹',
          weeks: const [1, 2, 3],
        ),
      ], revision: '000000000000000001:dev-a');
      final changed = await store.merge('dev-b', {
        'revision': '000000000000000002:dev-b',
        'digest': 'different',
        'cleared': false,
        'courses': [
          {
            'name': '大学物理',
            'weekday': 2,
            'start': 510,
            'end': 605,
            'room': '',
            'teacher': '',
            'weeks': [1, 2, 3],
          },
        ],
      });
      expect(changed, isTrue);
      expect(store.courses.single.teacher, '谢莹');
      expect(store.courses.single.room, '莲4-205');
    });

    testWidgets('course block keeps room bottom-most and teacher above room',
        (tester) async {
      final app = await _createAppState();
      addTearDown(app.dispose);
      await app.scheduleStore.seedCourses([
        ScheduleCourse(
          name: 'Python程序设计',
          weekday: 1,
          start: 510,
          end: 605,
          room: '莲4-106',
          teacher: '王贵财',
          weeks: const [1],
        ),
      ]);
      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: SchedulePage(
              appState: app,
              now: () => DateTime(2026, 9, 2, 10),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('王贵财'), findsOneWidget);
      expect(find.text('莲4-106'), findsOneWidget);
      final teacherDy = tester.getTopLeft(find.text('王贵财')).dy;
      final roomDy = tester.getTopLeft(find.text('莲4-106')).dy;
      expect(roomDy, greaterThan(teacherDy));
      expect(find.byKey(const ValueKey('schedule-gap-4')), findsOneWidget);
      expect(find.byKey(const ValueKey('schedule-gap-8')), findsOneWidget);
    });
  });

  group('M2 Bug 2/6/8: Mode-specific dock & click-only popover', () {
    testWidgets('PC assistant mode hides telemetry & rewind, keeps access',
        (tester) async {
      final app = await _createAppState(workMode: false);
      addTearDown(app.dispose);
      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: AiAssistantPage(appState: app, desktopLayout: true),
      ));
      await tester.pumpAndSettle();
      expect(find.text('部分访问'), findsOneWidget);
      expect(find.byKey(const ValueKey('any-telemetry-trigger')), findsNothing);
      expect(find.text('回退'), findsNothing);
    });

    testWidgets(
        'PC work mode shows 0 tok/s without ≈ and opens click-only popover',
        (tester) async {
      final app = await _createAppState(workMode: true);
      addTearDown(app.dispose);
      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: AiAssistantPage(appState: app, desktopLayout: true),
      ));
      await tester.pumpAndSettle();
      expect(find.text('0 tok/s'), findsOneWidget);
      expect(find.textContaining('≈'), findsNothing);
      expect(find.text('回退'), findsOneWidget);
      expect(find.byKey(const ValueKey('any-telemetry-popover')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('any-telemetry-trigger')));
      await tester.pumpAndSettle();
      expect(
          find.byKey(const ValueKey('any-telemetry-popover')), findsOneWidget);
      expect(find.textContaining('输出速率：0 tok/s'), findsOneWidget);
    });

    testWidgets('Android assistant mode removes top telemetry strip completely',
        (tester) async {
      final app = await _createAppState(workMode: false);
      addTearDown(app.dispose);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: AiAssistantPage(appState: app, desktopLayout: false),
      ));
      await tester.pumpAndSettle();
      expect(
          find.byKey(const ValueKey('any-mobile-tele-strip')), findsNothing);
      expect(find.text('完全访问'), findsNothing);
      expect(find.byTooltip('添加图片'), findsOneWidget);
    });
  });

  group('M3 Bug 3: Security, Sandbox, MCP, Vision, GUI, Phone RPC', () {
    test('AnySecurity strips secret env keys and redacts output tokens', () {
      final clean = AnySecurity.sanitizeChildEnvironment({
        'PATH': r'C:\Windows\System32',
        'OPENAI_API_KEY': 'sk-1234567890abcdefghijklmnop',
        'MY_SECRET_TOKEN': 'tok-abcdefghijk12345',
        'GITHUB_TOKEN': 'ghp_1234567890123456789012345',
      });
      expect(clean.containsKey('PATH'), isTrue);
      expect(clean.containsKey('OPENAI_API_KEY'), isFalse);
      expect(clean.containsKey('MY_SECRET_TOKEN'), isFalse);
      expect(clean.containsKey('GITHUB_TOKEN'), isFalse);

      final redacted = AnySecurity.redactSecrets(
        'key=sk-1234567890abcdefghijklmnop custom=super-secret-value-123',
        knownSecrets: const ['super-secret-value-123'],
      );
      expect(redacted, isNot(contains('sk-1234567890abcdefghijklmnop')));
      expect(redacted, isNot(contains('super-secret-value-123')));
      expect(redacted, contains('[REDACTED_SECRET]'));
    });

    test('AnyCodeSandbox executes locally with sanitized env and redaction',
        () async {
      final dir = await Directory.systemTemp.createTemp('yc-sb-test-');
      addTearDown(() => dir.delete(recursive: true));
      final result = await AnyCodeSandbox.run(
        language: Platform.isWindows ? 'powershell' : 'sh',
        code: Platform.isWindows
            ? r'Write-Output "hello secret=my-very-secret-key-99"'
            : 'echo "hello secret=my-very-secret-key-99"',
        workspaceDir: dir.path,
        timeoutSec: 60,
        useDockerOverride: false,
        secrets: const ['my-very-secret-key-99'],
      );
      expect(result.exitCode, 0);
      if (Platform.isWindows) {
        expect(result.backend, 'job_object');
      }
      expect(result.stdout, contains('hello'));
      expect(result.stdout, isNot(contains('my-very-secret-key-99')));
      expect(result.stdout, contains('[REDACTED_SECRET]'));
    }, timeout: const Timeout(Duration(seconds: 90)));

    test('McpClientManager connects over Streamable HTTP and calls tool',
        () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        final msg = jsonDecode(await utf8.decoder.bind(req).join())
            as Map<String, dynamic>;
        final id = msg['id'];
        final method = msg['method'];
        req.response.headers.contentType = ContentType.json;
        req.response.headers.set('Mcp-Session-Id', 'sess-1');
        if (method == 'initialize') {
          req.response.write(jsonEncode({
            'jsonrpc': '2.0',
            'id': id,
            'result': {'protocolVersion': '2025-03-26', 'capabilities': {}},
          }));
        } else if (method == 'tools/list') {
          req.response.write(jsonEncode({
            'jsonrpc': '2.0',
            'id': id,
            'result': {
              'tools': [
                {
                  'name': 'ping_echo',
                  'description': 'Echo back text',
                  'inputSchema': {
                    'type': 'object',
                    'properties': {
                      'text': {'type': 'string'}
                    }
                  },
                }
              ],
            },
          }));
        } else if (method == 'tools/call') {
          final args = msg['params']['arguments'] as Map;
          req.response.write(jsonEncode({
            'jsonrpc': '2.0',
            'id': id,
            'result': {
              'content': [
                {'type': 'text', 'text': 'echo:${args['text']}'}
              ]
            },
          }));
        }
        await req.response.close();
      });

      final temp = await Directory.systemTemp.createTemp('yc-mcp-test-');
      addTearDown(() => temp.delete(recursive: true));
      final cfgPath = '${temp.path}${Platform.pathSeparator}mcp_servers.json';
      final mgr = McpClientManager(configFilePath: cfgPath);
      await mgr.upsertServer(McpServerConfig(
        id: 'local',
        transport: 'http',
        url: 'http://127.0.0.1:${server.port}/mcp',
        headers: const {'Authorization': 'Bearer secret-mcp-token-12345'},
      ));
      expect(mgr.stateOf('local').connected, isTrue);
      expect(mgr.openaiToolSchemas().length, 1);
      final persisted = await File(cfgPath).readAsString();
      expect(persisted, isNot(contains('secret-mcp-token-12345')));
      expect(persisted, contains('__SECURE__'));
      final reloaded = McpClientManager(configFilePath: cfgPath);
      await reloaded.load();
      expect(
        reloaded.servers.single.headers['Authorization'],
        'Bearer secret-mcp-token-12345',
      );
      final out = await mgr.callNamespacedTool(
        'mcp__local__ping_echo',
        {'text': 'ok'},
      );
      expect(out, 'echo:ok');
    });

    test('AnyVision probes PNG header dimensions cleanly', () {
      final png = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // signature
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR
        0x00, 0x00, 0x01, 0x20, // width = 288
        0x00, 0x00, 0x00, 0x90, // height = 144
      ]);
      final (w, h) = AnyVision.probeDimensions(png);
      expect(w, 288);
      expect(h, 144);
    });

    test('AnyGuiAutomation respects global emergencyStop fail-safe', () async {
      AnyGuiAutomation.emergencyStop = true;
      addTearDown(() => AnyGuiAutomation.emergencyStop = false);
      if (Platform.isWindows) {
        final msg =
            await AnyGuiAutomation.perform(action: 'click', x: 10, y: 10);
        expect(msg, contains('急停'));
      } else {
        expect(AnyGuiAutomation.checkFailSafeTriggered(), isTrue);
      }
    });

    test('PhoneRpcService denies unauthorized and jails file_read', () async {
      final dir = await Directory.systemTemp.createTemp('yc-rpc-test-');
      addTearDown(() => dir.delete(recursive: true));
      await File('${dir.path}${Platform.pathSeparator}note.txt')
          .writeAsString('hello phone');
      final svc = PhoneRpcService();

      final denied = await svc.handleRequest(
        {
          'method': 'file_read',
          'params': {'path': 'note.txt'}
        },
        sharedDir: dir.path,
      );
      expect(denied['ok'], isFalse);
      expect(denied['code'], 'PERMISSION_DENIED');

      await svc.update(const PhoneRpcPermissions(fileRead: true));
      final ok = await svc.handleRequest(
        {
          'method': 'file_read',
          'params': {'path': 'note.txt'}
        },
        sharedDir: dir.path,
      );
      expect(ok['ok'], isTrue);
      expect((ok['data'] as Map)['text'], 'hello phone');

      final traversal = await svc.handleRequest(
        {
          'method': 'file_read',
          'params': {'path': '../secret.txt'}
        },
        sharedDir: dir.path,
      );
      expect(traversal['ok'], isFalse);
      expect(traversal['code'], 'PATH_REJECTED');

      final hook = await svc.handleRequest(
        {'method': 'accessibility_hook_status'},
        sharedDir: dir.path,
      );
      expect(hook['ok'], isTrue);
      expect((hook['data'] as Map)['protocol'], 'mobile-mcp-reserved-v1');
    });
  });

  group('M4 Bug 4 & M5 Bug 5 & M6 Bug 7: Scroll, Anim, Unlock', () {
    testWidgets('small upward scroll (24px) stays unlocked and shows pill',
        (tester) async {
      final app = await _createAppState(workMode: false);
      addTearDown(app.dispose);
      for (var i = 0; i < 30; i++) {
        await app.anySessions.appendMessage(
          AnySessionStore.assistantId,
          AnyChatMessage(
            id: 'm-$i',
            role: i.isEven ? 'user' : 'assistant',
            content: '第 $i 条消息内容，用于验证轻微上滑不回吸。',
            timestamp: DateTime.now(),
          ),
        );
      }
      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: AiAssistantPage(appState: app, desktopLayout: true),
      ));
      await tester.pumpAndSettle();

      final listFinder = find.byType(ListView).first;
      final listWidget = tester.widget<ListView>(listFinder);
      final controller = listWidget.controller!;
      controller.jumpTo(24);
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(24, 1));
      expect(find.byKey(const ValueKey('any-jump-bottom')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('any-jump-bottom')));
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(0, 1));
    });

    testWidgets('StreamingFadeText and ThinkingStreamCard animate cleanly',
        (tester) async {
      var expanded = true;
      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Column(
              children: [
                ThinkingStreamCard(
                  title: '思考中',
                  leading: const Icon(Icons.auto_awesome, size: 16),
                  expanded: expanded,
                  active: true,
                  textStyle: const TextStyle(fontSize: 13),
                  livePrefix: '已分析',
                  liveChunks: const [
                    StreamingChunk(id: 1, text: '问题', createdAtMs: 0),
                  ],
                  onToggle: () => setState(() => expanded = !expanded),
                ),
                const StreamingFadeText(
                  prefix: '回答：',
                  chunks: [
                    StreamingChunk(id: 2, text: 'ok', createdAtMs: 0),
                  ],
                  active: true,
                  showCursorDot: true,
                  style: TextStyle(fontSize: 14),
                ),
              ],
            ),
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('思考中'), findsOneWidget);
      await tester.tap(find.text('思考中'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(expanded, isFalse);
    });

    testWidgets('M6 Bug 7 & M7 Bug 9: busy stays unlocked and stop keeps thought',
        (tester) async {
      final pending = Completer<Map<String, dynamic>>();
      final app = await _createAppState(
        workMode: false,
        anyCompletion: (provider, model, request, {onDelta}) {
          onDelta?.call('半截正文');
          return pending.future;
        },
      );
      addTearDown(app.dispose);
      await app.anyConfig.upsertProvider(const AnyProvider(
        id: 'p1',
        presetId: 'openai',
        name: 'TestAI',
        baseUrl: 'https://api.openai.com/v1',
        apiKey: 'sk-test1234567890abcdef',
        models: ['gpt-5'],
      ));
      await app.anySessions.appendMessage(
        AnySessionStore.assistantId,
        AnyChatMessage(
          id: 'prev-a',
          role: 'assistant',
          content: '历史回复',
          timestamp: DateTime(2026, 12, 22, 9, 0),
        ),
      );
      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: AiAssistantPage(appState: app, desktopLayout: true),
      ));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '测试并发与停止');
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      // 生成中：发送按钮变为停止，但模式切换、设置、复制、收藏全部可交互
      expect(find.byTooltip('停止'), findsOneWidget);
      final modeInk = tester.widget<InkWell>(
        find.ancestor(
          of: find.text('助手模式'),
          matching: find.byType(InkWell),
        ).first,
      );
      expect(modeInk.onTap, isNotNull);
      expect(
        tester
            .widget<IconButton>(find.ancestor(
              of: find.byTooltip('加入收藏夹'),
              matching: find.byType(IconButton),
            ))
            .onPressed,
        isNotNull,
      );
      expect(
        tester
            .widget<IconButton>(find.ancestor(
              of: find.byTooltip('复制').first,
              matching: find.byType(IconButton),
            ))
            .onPressed,
        isNotNull,
      );

      await tester.tap(find.byTooltip('停止'));
      await tester.pumpAndSettle();
      pending.complete({'role': 'assistant', 'content': '迟到内容'});
      await tester.pumpAndSettle();

      final saved = app.anySessions.assistantSession.messages.last;
      expect(saved.content, '半截正文');
    });
  });

  group('M7 Bug 9: Reasoning effort normalization & cancel isolation', () {
    test('normalizeReasoningParams maps minimal to low on Spark/compat', () {
      const spark = AnyProvider(
        id: 'spark',
        presetId: 'spark',
        name: 'Spark',
        baseUrl: 'https://spark-api-open.xf-yun.com/v1',
        apiKey: 'k',
        models: ['spark-x2.6'],
      );
      expect(
        normalizeReasoningParams(spark, 'spark-x2.6', 'minimal'),
        {'reasoning_effort': 'low'},
      );
      expect(normalizeReasoningParams(spark, 'spark-x2.6', 'auto'), isEmpty);

      const openai = AnyProvider(
        id: 'openai',
        presetId: 'openai',
        name: 'OpenAI',
        baseUrl: 'https://api.openai.com/v1',
        apiKey: 'k',
        models: ['gpt-5'],
      );
      expect(
        normalizeReasoningParams(openai, 'gpt-5', 'minimal'),
        {'reasoning_effort': 'minimal'},
      );
    });

    test('AnyCancellation completes onCancelled and notifies onStop once',
        () async {
      final token = AnyCancellation();
      var stops = 0;
      var completed = false;
      token.onStop = () => stops++;
      unawaited(token.onCancelled.then((_) => completed = true));
      token.stop();
      await token.onCancelled;
      expect(token.stopped, isTrue);
      expect(stops, 1);
      expect(completed, isTrue);
      expect(sendAnyTask, isA<Function>());
      expect(serveAnyTask, isA<Function>());
    });
  });
}

Future<AppState> _createAppState({
  bool workMode = false,
  AnyCompletionFn? anyCompletion,
}) async {
  final app = AppState(anyCompletion: anyCompletion);
  final identity = await DeviceIdentity.generate('测试电脑');
  app.identityService.identity = identity;
  final scheduleStore = ScheduleStore(localDeviceId: identity.id);
  await scheduleStore.load();
  await app.pluginRegistry.load();
  await app.anyConfig.load();
  await app.anyConfig.setWorkMode(workMode);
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
  return app;
}
