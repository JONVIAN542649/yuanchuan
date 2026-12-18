import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_file_drop/reminders/assistant.dart';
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
  Completion completion = complete,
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
    aiCompletion: completion,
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
    await tester.pumpWidget(MaterialApp(home: MobileHome(appState: h.appState)));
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
    expect(find.textContaining('已创建待办', findRichText: true), findsWidgets);
    expect(find.textContaining('未执行操作', findRichText: true), findsNothing);

    // 切到「插件」添加「待办」，点击卡片打开即可看到已创建的待办。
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

  testWidgets('首页：会话紧接在线状态，旧快捷入口与「会话」「锁头」不再出现', (tester) async {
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
    expect(status, findsOneWidget);
    final statusY = tester.getBottomLeft(status).dy;
    final conversationY = tester.getTopLeft(find.text('书房电脑')).dy;
    expect(conversationY, greaterThan(statusY));
    expect(conversationY - statusY, lessThan(70));

    // 没添加任何插件：首页不出现「插件」分隔标题，也没有课表行或空白占位。
    expect(find.text('课表'), findsNothing);
    expect(find.byIcon(Icons.calendar_today_outlined), findsNothing);
    // 可见的「插件」文字只有底栏那一个入口。
    expect(find.text('插件'), findsOneWidget);

    // 底栏固定三项：首页 / Any / 插件。
    final bar = find.byKey(const ValueKey('mobile-bottom-bar'));
    expect(bar, findsOneWidget);
    expect(find.descendant(of: bar, matching: find.byType(Icon)),
        findsNWidgets(3));
    expect(find.descendant(of: bar, matching: find.text('首页')), findsOneWidget);
    expect(find.descendant(of: bar, matching: find.text('Any')), findsOneWidget);
    expect(find.descendant(of: bar, matching: find.text('插件')), findsOneWidget);
  });

  testWidgets('首页插件区按用户顺序竖排显示全部可见插件，底栏固定三项', (tester) async {
    _phoneViewport(tester);
    const catalog = [
      PluginDescriptor(id: 'schedule', name: '课表'),
      PluginDescriptor(id: 'notes', name: '笔记'),
      PluginDescriptor(id: 'timer', name: '计时'),
    ];
    final h = await _createHarness(catalog: catalog);
    addTearDown(h.appState.dispose);
    final registry = h.appState.pluginRegistry;
    await registry.load();
    for (final id in ['schedule', 'notes', 'timer']) {
      await registry.add(id);
    }
    await registry.reorder(2, 0); // 计时, 课表, 笔记
    await registry.setShown('notes', false); // 笔记隐藏

    await tester
        .pumpWidget(MaterialApp(home: MobileHome(appState: h.appState)));
    await tester.pumpAndSettle();

    // 三个已添加插件都显示，不是写死两个；顺序按用户排定；隐藏的不显示。
    expect(find.text('计时'), findsOneWidget);
    expect(find.text('课表'), findsOneWidget);
    expect(find.text('笔记'), findsNothing);
    final timerY = tester.getTopLeft(find.text('计时')).dy;
    final scheduleY = tester.getTopLeft(find.text('课表')).dy;
    expect(scheduleY, greaterThan(timerY));

    // 课表行只显示名字，不放副标题或说明。
    final scheduleRow =
        find.ancestor(of: find.text('课表'), matching: find.byType(InkWell));
    expect(find.descendant(of: scheduleRow, matching: find.byType(Text)),
        findsOneWidget);

    // 插件区在会话列表之后、底栏之上。
    final bar = find.byKey(const ValueKey('mobile-bottom-bar'));
    expect(find.descendant(of: bar, matching: find.byType(Icon)),
        findsNWidgets(3));
    expect(tester.getBottomLeft(find.text('课表')).dy,
        lessThan(tester.getTopLeft(bar).dy));
  });

  testWidgets('插件标签页：添加课表后首页出现课表行，单击一次进入今天与明天', (tester) async {
    _phoneViewport(tester);
    final h = await _createHarness();
    addTearDown(h.appState.dispose);

    await tester
        .pumpWidget(MaterialApp(home: MobileHome(appState: h.appState)));
    await tester.pumpAndSettle();
    expect(find.text('课表'), findsNothing);

    final bar = find.byKey(const ValueKey('mobile-bottom-bar'));
    void checkBar() {
      final decoration = tester.widget<Container>(bar).decoration as BoxDecoration;
      expect(decoration.color, Colors.transparent);
      for (final icon in [
        Icons.home_outlined,
        Icons.auto_awesome_outlined,
        Icons.grid_view_outlined,
      ]) {
        expect(find.descendant(of: bar, matching: find.byIcon(icon)),
            findsOneWidget);
      }
    }

    checkBar();
    // 底栏「插件」打开管理页。
    await tester.tap(find.byKey(const ValueKey('nav-plugins')));
    await tester.pumpAndSettle();
    checkBar();
    expect(find.text('还没有添加插件。添加后会出现在首页「插件」下面。'), findsOneWidget);
    expect(find.text('可添加'), findsOneWidget);
    expect(find.text('课表'), findsOneWidget);

    // 添加课表：默认显示在首页。
    await tester.tap(find.text('课表'));
    await tester.pumpAndSettle();
    expect(h.appState.pluginRegistry.isAdded('schedule'), isTrue);
    expect(h.appState.pluginRegistry.isShown('schedule'), isTrue);
    expect(find.text('显示在首页'), findsOneWidget);
    // 底栏始终三项——插件多了、切了标签页也不变。
    expect(find.descendant(of: bar, matching: find.byType(Icon)),
        findsNWidgets(3));

    // 回首页：插件分隔标题 + 课表一行。
    await tester.tap(find.byKey(const ValueKey('nav-home')));
    await tester.pumpAndSettle();
    expect(find.text('课表'), findsOneWidget);
    expect(find.text('插件'), findsNWidgets(2)); // 分隔标题 + 底栏入口

    // 单击一次课表 → 默认就是今天在上、明天在下，不需要再点日期。
    await tester.tap(find.text('课表'));
    await tester.pumpAndSettle();
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('明天'), findsOneWidget);
    expect(find.text('今天无课'), findsOneWidget);
    expect(find.text('明天无课'), findsOneWidget);
    expect(find.text('本周'), findsOneWidget);
    expect(find.text('今明'), findsOneWidget);
    expect(tester.getTopLeft(find.text('明天')).dy,
        greaterThan(tester.getTopLeft(find.text('今天')).dy));

    // 「本周」另放入口，不取代默认视图。
    await tester.tap(find.text('本周'));
    await tester.pumpAndSettle();
    expect(find.text('还没有课表，点右上角导入一份 CSV'), findsOneWidget);
    expect(find.text('今天无课'), findsNothing);
  });

  testWidgets('课表页：今天和明天的全部课程按时间排好，离线对端显示待同步', (tester) async {
    _phoneViewport(tester);
    final h = await _createHarness(devices: [pc]);
    addTearDown(h.appState.dispose);
    final now = DateTime.now();
    final today = now.weekday;
    final tomorrow = today == 7 ? 1 : today + 1;
    await h.scheduleStore.seedCourses([
      // 故意倒序放，验证按开始时间排。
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

    expect(find.text('今天'), findsOneWidget);
    expect(find.text('明天'), findsOneWidget);
    expect(find.text('今天无课'), findsNothing);
    expect(find.text('明天无课'), findsNothing);

    // 今天两门都在，且早课排在下午课前面。
    expect(find.text('今日早课'), findsOneWidget);
    expect(find.text('今日下午课'), findsOneWidget);
    expect(tester.getTopLeft(find.text('今日早课')).dy,
        lessThan(tester.getTopLeft(find.text('今日下午课')).dy));
    // 课程名、时间、教室都显示。
    expect(find.text('08:00'), findsOneWidget);
    expect(find.text('09:40'), findsOneWidget);
    expect(find.text('早课教室'), findsOneWidget);
    expect(find.text('14:00'), findsOneWidget);
    expect(find.text('下午教室'), findsOneWidget);

    // 明天接在今天下面。
    expect(tester.getTopLeft(find.text('明天')).dy,
        greaterThan(tester.getTopLeft(find.text('今日下午课')).dy));
    expect(find.text('明日课程'), findsOneWidget);
    expect(find.text('10:00'), findsOneWidget);
    expect(find.text('11:30'), findsOneWidget);
    expect(find.text('明日教室'), findsOneWidget);

    // 对端离线：明确写待同步，不假装已同步。
    expect(find.textContaining('书房电脑 离线，课表待同步'), findsOneWidget);
    expect(find.textContaining('已同步到'), findsNothing);

    // 「本周」入口：列出所有有课的星期。
    await tester.tap(find.text('本周'));
    await tester.pumpAndSettle();
    expect(find.text('今日早课'), findsOneWidget);
    expect(find.text('今日下午课'), findsOneWidget);
    expect(find.text('明日课程'), findsOneWidget);
    expect(find.text(weekdayNames[today - 1]), findsOneWidget);
    expect(find.text(weekdayNames[tomorrow - 1]), findsOneWidget);
  });
}
