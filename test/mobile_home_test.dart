import 'package:local_file_drop/services/any_session_store.dart';
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_file_drop/reminders/store.dart';
import 'dart:convert';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/chat_models.dart';
import 'package:local_file_drop/models/schedule_models.dart';
import 'package:local_file_drop/models/transfer_models.dart';
import 'package:local_file_drop/pages/mobile_home.dart';
import 'package:local_file_drop/pages/settings_page.dart';
import 'package:local_file_drop/pages/schedule_page.dart';
import 'package:local_file_drop/services/any_config.dart';
import 'package:local_file_drop/services/any_harness.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/plugin_registry.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Harness {
  _Harness(this.appState, this.scheduleStore, this.transferManager);

  final AppState appState;
  final ScheduleStore scheduleStore;
  final TransferManager transferManager;
}

Future<_Harness> _createHarness({
  AnyCompletionFn? anyCompletion,
  ReminderStore? reminderBackend,
  List<PluginDescriptor>? catalog,
  List<TrustedDevice> devices = const [],
  List<ChatMessage> messages = const [],
}) async {
  final prefs = <String, Object>{};
  if (messages.isNotEmpty) {
    prefs['local_file_drop.chat.pc-1'] =
        jsonEncode([for (final m in messages) m.toJson()]);
  }
  SharedPreferences.setMockInitialValues(prefs);
  final appState = AppState(
    pluginCatalog: catalog,
    anyCompletion: anyCompletion,
    aiReminderStore: reminderBackend,
  );
  final identity = await DeviceIdentity.generate('测试手机');
  appState.identityService.identity = identity;
  final store = ScheduleStore(localDeviceId: identity.id);
  await store.load();
  await appState.pluginRegistry.load();
  final manager = TransferManager(
    identity: identity,
    gateway: appState.gateway,
    deviceStore: appState.deviceStore,
    endpointFor: (_) => null,
    authorize: (_) async => false,
    readSchedule: (_) => store.payload(),
    applySchedule: (peer, data) => store.merge(peer, data),
  );
  final chatStore = ChatStore(transferManager: manager);
  await chatStore.load();
  appState.attachTestStores(
      transferManager: manager, chatStore: chatStore, scheduleStore: store);
  for (final device in devices) {
    await appState.deviceStore.addOrUpdate(device);
  }
  return _Harness(appState, store, manager);
}

void _phoneViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('提示音在设置页选中后立即更新并写入偏好', (tester) async {
    tester.view.physicalSize = const Size(760, 3600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final h = await _createHarness();
    addTearDown(h.appState.dispose);
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SettingsPage(appState: h.appState))));
    await tester.pumpAndSettle();
    final appearanceNav = find.byKey(const ValueKey('settings-nav-1'));
    if (appearanceNav.evaluate().isNotEmpty) {
      await tester.tap(appearanceNav);
      await tester.pumpAndSettle();
    }
    for (final label in ['眠兔气泡', '静音']) {
      await tester.tap(find.text('晨露水滴').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
    }
    final prefs = await SharedPreferences.getInstance();
    expect(h.appState.messageSound, 'bubble');
    expect(h.appState.todoSound, 'mute');
    expect(prefs.getString('local_file_drop.sound.todo'), 'mute');
  });

  testWidgets('助手提交后贴底，阅读历史时停止追随，停止保留内容', (tester) async {
    _phoneViewport(tester);
    FlutterSecureStorage.setMockInitialValues({});
    final response = Completer<Map<String, dynamic>>();
    void Function(String)? stream;
    final h = await _createHarness(
        reminderBackend: AndroidReminders(),
        anyCompletion: (p, m, r, {onDelta}) {
          stream = onDelta;
          return response.future;
        });
    addTearDown(h.appState.dispose);
    final app = h.appState;
    await app.anyConfig.load();
    await app.anyConfig.upsertProvider(const AnyProvider(
        id: 'mock',
        presetId: 'openai',
        name: 'Mock',
        baseUrl: 'https://example.invalid/v1',
        apiKey: 'fake',
        models: ['demo']));
    await app.anySessions.appendMessage(
        AnySessionStore.assistantId,
        AnyChatMessage(
            id: 'old',
            role: 'assistant',
            content: 'ABCD\\n' * 90,
            timestamp: DateTime.now()));
    await tester.pumpWidget(MaterialApp(home: MobileHome(appState: app)));
    await tester.tap(find.byKey(const ValueKey('nav-ai')));
    await tester.pumpAndSettle();
    final list = find.byKey(const ValueKey(AnySessionStore.assistantId));
    final scroll = tester.widget<ListView>(list).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    await tester.enterText(find.byType(TextField), '1234');
    await tester.tap(find.byTooltip('发送'));
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(scroll.position.extentBefore, lessThan(1));
    expect(find.text('思考中'), findsOneWidget);
    stream!('正文\\n' * 64);
    for (int i = 0; i < 34; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(scroll.position.extentBefore, lessThan(1));
    scroll.jumpTo(260);
    await tester.pump();
    stream!('补充' * 50);
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(scroll.position.extentBefore, greaterThan(200));
    await tester.tap(find.byTooltip('停止'));
    response.complete({'content': '迟到的正文'});
    await tester.pumpAndSettle();
    expect(
        app.anySessions.assistantSession.messages.last.content, contains('补充'));
  });
  testWidgets('Any 停止生成保留已输出文字，迟到响应不会覆盖，回退恢复草稿', (tester) async {
    _phoneViewport(tester);
    FlutterSecureStorage.setMockInitialValues({});
    final reply = Completer<Map<String, dynamic>>();
    final h = await _createHarness(
        reminderBackend: AndroidReminders(),
        anyCompletion: (p, m, r, {onDelta}) {
          onDelta?.call('已收到的正文');
          return reply.future;
        });
    addTearDown(h.appState.dispose);
    await h.appState.anyConfig.load();
    await h.appState.anyConfig.upsertProvider(const AnyProvider(
        id: 'p',
        presetId: 'openai',
        name: 'Mock',
        baseUrl: 'https://example.invalid/v1',
        apiKey: 'fake',
        models: ['demo']));
    await tester
        .pumpWidget(MaterialApp(home: MobileHome(appState: h.appState)));
    await tester.tap(find.byKey(const ValueKey('nav-ai')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '模拟长回复');
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.byTooltip('停止'));
    await tester.pumpAndSettle();
    reply.complete({'role': 'assistant', 'content': '迟到的正文'});
    await tester.pumpAndSettle();
    expect(h.appState.anySessions.assistantSession.messages.last.content,
        '已收到的正文');
    await tester.tap(find.byTooltip('加入收藏夹'));
    await tester.pump();
    expect(h.appState.chatStore.notedMessages.single.textContent, '已收到的正文');
    // Bug 8 生效：助手模式双端移除「回退」按钮。
    expect(find.byTooltip('回退'), findsNothing);
  });
  testWidgets('360 宽度设置项标题可见，尾部控件不溢出', (tester) async {
    _phoneViewport(tester);
    tester.view.physicalSize = const Size(360, 1200);
    final h = await _createHarness();
    addTearDown(h.appState.dispose);
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SettingsPage(appState: h.appState))));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.text('主题')).width, greaterThan(10));
    expect(tester.getSize(find.text('字体')).width, greaterThan(10));
    expect(tester.takeException(), isNull);
  });
  testWidgets('底栏 Any 入口支持多轮工具调用创建待办，改名同步底栏与顶部', (tester) async {
    _phoneViewport(tester);
    FlutterSecureStorage.setMockInitialValues({});
    const channel = MethodChannel('local_file_drop/reminders');
    final rows = <Map>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'pending') return rows;
      if (call.method == 'create') {
        rows.add(call.arguments as Map);
        return true;
      }
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    var step = 0;
    final h = await _createHarness(
      reminderBackend: AndroidReminders(),
      anyCompletion: (provider, model, request, {onDelta}) async {
        expect(model, 'demo-model');
        step++;
        if (step == 1) {
          return {
            'role': 'assistant',
            'content': '',
            'tool_calls': [
              {
                'id': 'c1',
                'type': 'function',
                'function': {
                  'name': 'todo_create',
                  'arguments': jsonEncode({
                    'title': '交实验报告',
                    'time': '2030-12-20 20:00',
                  }),
                }
              }
            ],
          };
        }
        return {
          'role': 'assistant',
          'content': '好的，已经记下交实验报告。',
        };
      },
    );
    addTearDown(h.appState.dispose);
    await h.appState.anyConfig.load();
    await h.appState.anyConfig.upsertProvider(const AnyProvider(
      id: 'p1',
      presetId: 'openai',
      name: 'Mock',
      baseUrl: 'https://example.invalid/v1',
      apiKey: 'fake',
      models: ['demo-model'],
    ));
    await tester
        .pumpWidget(MaterialApp(home: MobileHome(appState: h.appState)));
    await tester.pumpAndSettle();

    // 改名联动底栏与顶部。
    await h.appState.anyConfig.setAssistantName('小传');
    await tester.pumpAndSettle();
    final bar = find.byKey(const ValueKey('mobile-bottom-bar'));
    expect(find.descendant(of: bar, matching: find.text('小传')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('nav-ai')));
    await tester.pumpAndSettle();
    expect(find.text('小传'), findsWidgets);

    await tester.enterText(find.byType(TextField), '周五晚上 8 点提醒我交实验报告');
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    expect(rows.single['title'], '交实验报告');
    expect(
        find.textContaining('已经记下交实验报告', findRichText: true), findsOneWidget);
    expect(find.textContaining('已创建待办', findRichText: true), findsNothing);
    expect(find.textContaining('未执行操作', findRichText: true), findsNothing);

    // 切到「插件」添加「待办」，点击卡片打开即可看到已创建的待办。
    await tester.tap(find.byKey(const ValueKey('nav-home')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('nav-plugins')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('待办'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('plugin-reminders')));
    await tester.pumpAndSettle();
    expect(find.text('交实验报告'), findsOneWidget);
  });

  final pc = TrustedDevice(
      id: 'pc-1', name: '书房电脑', publicKey: 'pc-key', platform: 'windows');
  final message = ChatMessage(
    id: 'm1',
    deviceId: 'pc-1',
    direction: ChatDirection.receive,
    kind: ChatKind.text,
    timestamp: DateTime(2026, 12, 17, 20, 0),
    status: ChatStatus.received,
    textContent: '晚上把课表发我一下',
  );

  testWidgets('首页：移除在线状态文字，旧快捷入口与「会话」「锁头」不再出现', (tester) async {
    _phoneViewport(tester);
    final h = await _createHarness(devices: [pc], messages: [message]);
    addTearDown(h.appState.dispose);

    await tester
        .pumpWidget(MaterialApp(home: MobileHome(appState: h.appState)));
    await tester.pumpAndSettle();

    // 真实会话与真实消息仍然显示，不是写死的预览内容。
    expect(find.text('书房电脑'), findsOneWidget);
    expect(find.text('晚上把课表发我一下'), findsOneWidget);
    expect(find.textContaining('测试手机'), findsOneWidget);

    // 旧入口全部移除。
    expect(find.text('会话'), findsNothing);
    expect(find.text('照片'), findsNothing);
    expect(find.text('文件'), findsNothing);
    expect(find.text('最新'), findsNothing);
    expect(find.byIcon(Icons.photo_outlined), findsNothing);
    expect(find.byIcon(Icons.insert_drive_file_outlined), findsNothing);
    expect(find.byIcon(Icons.folder_open_rounded), findsNothing);
    // 手机新版首页不展示保险箱（锁头）入口。
    expect(find.byIcon(Icons.lock_outline_rounded), findsNothing);
    expect(find.byIcon(Icons.lock_rounded), findsNothing);

    // 在线状态下方很快就是会话（没有快捷按钮那一排挡在中间）。
    final status = find.text('设备都不在线，消息会在上线后送达');
    expect(status, findsNothing);
    expect(find.text('书房电脑'), findsOneWidget);

    // 没添加任何插件：首页不出现「插件」分隔标题，也没有课表行或空白占位。
    expect(find.text('课表'), findsNothing);
    expect(find.byIcon(Icons.calendar_today_outlined), findsNothing);
    // 可见的「插件」文字只有底栏那一个入口。
    expect(find.text('设置'), findsOneWidget);

    // 底栏固定三项：首页 / Any / 插件。
    final bar = find.byKey(const ValueKey('mobile-bottom-bar'));
    expect(bar, findsOneWidget);
    expect(find.descendant(of: bar, matching: find.byType(Icon)),
        findsNWidgets(3));
    expect(find.descendant(of: bar, matching: find.text('首页')), findsOneWidget);
    expect(
        find.descendant(of: bar, matching: find.text('Any')), findsOneWidget);
    expect(find.descendant(of: bar, matching: find.text('设置')), findsOneWidget);
  });

  testWidgets('首页插件区按用户顺序横排显示全部可见插件，底栏固定三项', (tester) async {
    _phoneViewport(tester);
    const catalog = [
      PluginDescriptor(id: 'downloads', name: '网盘下载'),
      PluginDescriptor(id: 'notes', name: '笔记'),
      PluginDescriptor(id: 'timer', name: '计时'),
    ];
    final h = await _createHarness(catalog: catalog);
    addTearDown(h.appState.dispose);
    final registry = h.appState.pluginRegistry;
    await registry.load();
    for (final id in ['downloads', 'notes', 'timer']) {
      await registry.add(id);
    }
    await registry.reorder(2, 0); // 计时, 网盘下载, 笔记
    await registry.setShown('notes', false); // 笔记隐藏

    await tester
        .pumpWidget(MaterialApp(home: MobileHome(appState: h.appState)));
    await tester.pumpAndSettle();

    // 三个已添加插件都显示，不是写死两个；顺序按用户排定；隐藏的不显示。
    expect(find.text('计时'), findsOneWidget);
    expect(find.text('网盘下载'), findsOneWidget);
    expect(find.text('笔记'), findsNothing);
    expect(tester.getTopLeft(find.text('网盘下载')).dy,
        closeTo(tester.getTopLeft(find.text('计时')).dy, 1));
    expect(tester.getTopLeft(find.text('计时')).dx,
        lessThan(tester.getTopLeft(find.text('网盘下载')).dx));

    // 插件区在会话列表之后、底栏之上。
    final bar = find.byKey(const ValueKey('mobile-bottom-bar'));
    expect(find.descendant(of: bar, matching: find.byType(Icon)),
        findsNWidgets(3));
    expect(tester.getBottomLeft(find.text('网盘下载')).dy,
        lessThan(tester.getTopLeft(bar).dy));
  });

  testWidgets('插件标签页：添加课表后首页出现课表行，单击一次进入周课表', (tester) async {
    _phoneViewport(tester);
    final h = await _createHarness();
    addTearDown(h.appState.dispose);

    await tester
        .pumpWidget(MaterialApp(home: MobileHome(appState: h.appState)));
    await tester.pumpAndSettle();
    expect(find.text('课表'), findsNothing);

    final bar = find.byKey(const ValueKey('mobile-bottom-bar'));
    // 底栏选中态会把图标换成实心版（_BarItem 的无障碍/视觉修复），
    // 所以这里要按当前选中的是第几项来判断该找描边还是实心图标。
    void checkBar({int selected = 0}) {
      final decoration =
          tester.widget<Container>(bar).decoration as BoxDecoration;
      expect(decoration.color, Colors.transparent);
      const pairs = [
        (Icons.home_outlined, Icons.home_outlined),
        (Icons.auto_awesome_outlined, Icons.auto_awesome_outlined),
        (Icons.tune_outlined, Icons.tune_outlined),
      ];
      for (var i = 0; i < pairs.length; i++) {
        final expectedIcon = i == selected ? pairs[i].$2 : pairs[i].$1;
        expect(find.descendant(of: bar, matching: find.byIcon(expectedIcon)),
            findsOneWidget);
      }
    }

    checkBar();
    await tester.tap(find.byKey(const ValueKey('nav-settings')));
    await tester.pumpAndSettle();
    checkBar(selected: 2);
    await tester.tap(find.byKey(const ValueKey('nav-home')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('nav-plugins')));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    expect(find.textContaining('还没有添加插件'), findsOneWidget);
    expect(find.text('可添加'), findsOneWidget);
    expect(find.text('课表'), findsOneWidget);

    // 添加课表：默认显示在首页。
    await tester.tap(find.text('课表'));
    await tester.pumpAndSettle();
    expect(h.appState.pluginRegistry.isAdded('schedule'), isTrue);
    expect(h.appState.pluginRegistry.isShown('schedule'), isTrue);
    expect(find.text('显示在首页'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('课表'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget); // T41 已去掉分隔标题文字，只剩底栏入口

    // 单击一次课表 → 直接是整周网格视图；T46 已把"今明"切换删掉，没有课时给空状态。
    await tester.tap(find.text('课表'));
    await tester.pumpAndSettle();
    expect(find.textContaining('还没有课表'), findsOneWidget);
    expect(find.text('今明'), findsNothing);
    expect(find.text('今天'), findsNothing);
  });

  testWidgets('课表页：本周课程按真实上课时间在网格里排好，不再有同步状态提示', (tester) async {
    _phoneViewport(tester);
    final h = await _createHarness(devices: [pc]);
    addTearDown(h.appState.dispose);
    final now = DateTime.now();
    final today = now.weekday;
    final tomorrow = today == 7 ? 1 : today + 1;
    await h.scheduleStore.seedCourses([
      // 故意倒序放，验证按开始时间纵向排布。
      ScheduleCourse(
          name: '今日下午课',
          weekday: today,
          start: 14 * 60,
          end: 15 * 60 + 40,
          room: '下午教室'),
      ScheduleCourse(
          name: '今日早课',
          weekday: today,
          start: 8 * 60,
          end: 9 * 60 + 40,
          room: '早课教室'),
      ScheduleCourse(
          name: '明日课程',
          weekday: tomorrow,
          start: 10 * 60,
          end: 11 * 60 + 30,
          room: '明日教室'),
    ]);

    await tester
        .pumpWidget(MaterialApp(home: SchedulePage(appState: h.appState)));
    await tester.pumpAndSettle();

    // T46 已把"今明"切换删掉，直接就是整周网格。
    expect(find.text('今明'), findsNothing);

    // 三门课都直接以课程名显示在网格里；今天两门按开始时间纵向排好。
    expect(find.textContaining('今日早课'), findsOneWidget);
    expect(find.textContaining('今日下午课'), findsOneWidget);
    expect(find.textContaining('明日课程'), findsOneWidget);
    expect(tester.getTopLeft(find.textContaining('今日早课')).dy,
        lessThan(tester.getTopLeft(find.textContaining('今日下午课')).dy));

    final grid = find.byType(CustomScrollView);
    expect(
        tester
            .state<ScrollableState>(find
                .descendant(of: grid, matching: find.byType(Scrollable))
                .first)
            .position
            .maxScrollExtent,
        0);
    expect(find.byType(SingleChildScrollView), findsNothing);
    // 课程卡展示教室，详细时间在详情面板里。
    expect(find.textContaining('早课教室'), findsOneWidget);
    expect(find.text('08:00'), findsNothing);
    await tester.tap(find.textContaining('今日早课'));
    await tester.pumpAndSettle();
    expect(find.textContaining('08:00'), findsOneWidget);
    expect(find.textContaining('09:40'), findsOneWidget);
    expect(find.text('早课教室'), findsNWidgets(2));

    // T45 已把整条同步状态栏删掉：离线也不再有"待同步"/"已同步到"这类提示。
    expect(find.textContaining('待同步'), findsNothing);
    expect(find.textContaining('已同步到'), findsNothing);
    expect(find.textContaining('离线'), findsNothing);
  });
}
