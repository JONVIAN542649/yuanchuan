// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/schedule_models.dart';
import 'package:local_file_drop/pages/ai_assistant_page.dart';
import 'package:local_file_drop/pages/desktop_shell.dart';
import 'package:local_file_drop/pages/devices_page.dart' show ChatMoreButton;
import 'package:local_file_drop/pages/edu_webview_import_page.dart';
import 'package:local_file_drop/pages/mobile_home.dart';
import 'package:local_file_drop/pages/schedule_page.dart';
import 'package:local_file_drop/services/any_config.dart';
import 'package:local_file_drop/services/any_harness.dart';
import 'package:local_file_drop/services/any_session_store.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/edu_universities.dart';
import 'package:local_file_drop/services/edu_webview_bridge.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<AppState> _makeAppState({
  Map<String, Object> prefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  FlutterSecureStorage.setMockInitialValues({});
  final app = AppState();
  final identity = await DeviceIdentity.generate('测试电脑');
  app.identityService.identity = identity;
  final scheduleStore = ScheduleStore(localDeviceId: identity.id);
  await scheduleStore.load();
  await app.pluginRegistry.load();
  await app.anyConfig.load();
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Q1: 独立极简底条 + 缓存命中纯百分比 + 气泡去回退', () {
    test('AnyCancellation.usage 兼容 OpenAI 与 DeepSeek 缓存命中字段', () {
      final token = AnyCancellation();
      final details = <Map<String, int?>>[];
      token.onUsageDetail = ({
        required int totalTokens,
        required int completionTokens,
        int? promptTokens,
        int? cachedTokens,
      }) {
        details.add({
          'total': totalTokens,
          'completion': completionTokens,
          'prompt': promptTokens,
          'cached': cachedTokens,
        });
      };
      // OpenAI / Qwen / Spark 格式
      token.usage({
        'prompt_tokens': 1000,
        'completion_tokens': 200,
        'total_tokens': 1200,
        'prompt_tokens_details': {'cached_tokens': 990},
      });
      // DeepSeek 格式
      token.usage({
        'prompt_tokens': 500,
        'completion_tokens': 100,
        'prompt_cache_hit_tokens': 450,
      });
      expect(details, [
        {'total': 1200, 'completion': 200, 'prompt': 1000, 'cached': 990},
        {'total': 600, 'completion': 100, 'prompt': 500, 'cached': 450},
      ]);
    });

    testWidgets('底条位于输入框正下方、用户气泡仅留复制且底条回退生效', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final app = await _makeAppState();
      addTearDown(app.dispose);
      await app.anySessions.appendMessage(
        AnySessionStore.assistantId,
        AnyChatMessage(
          id: 'u1',
          role: 'user',
          content: '测试用户消息',
          originalText: '测试用户消息',
          timestamp: DateTime(2026, 12, 21, 10, 0),
        ),
      );
      await app.anySessions.appendMessage(
        AnySessionStore.assistantId,
        AnyChatMessage(
          id: 'a1',
          role: 'assistant',
          content: '测试回复',
          timestamp: DateTime(2026, 12, 21, 10, 1),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(home: AiAssistantPage(appState: app)),
      );
      await tester.pumpAndSettle();

      // 独立底条在输入框正下方
      final inputBox = tester.getRect(find.byKey(const ValueKey('any-input-box')));
      final bottomStrip =
          tester.getRect(find.byKey(const ValueKey('any-bottom-strip')));
      expect(bottomStrip.top, greaterThanOrEqualTo(inputBox.bottom));

      // 输入框内部仅留 + 与发送按钮
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('any-input-box')),
          matching: find.byTooltip('添加附件'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('any-input-box')),
          matching: find.byTooltip('发送'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('any-input-box')),
          matching: find.byTooltip('回退'),
        ),
        findsNothing,
      );

      // 气泡下只保留 1 个「回退」（统一收口在底条）
      expect(find.byTooltip('回退'), findsOneWidget);
      final rewindPos = tester.getCenter(find.byTooltip('回退'));
      expect(rewindPos.dy, greaterThan(inputBox.bottom));
      final modelBtnPos = tester.getTopLeft(find.textContaining('选择模型'));
      expect(rewindPos.dx, lessThan(modelBtnPos.dx));

      // 反向顺序：助手消息仍有「加入收藏夹」，且用户消息仅保留复制
      expect(find.byTooltip('加入收藏夹'), findsOneWidget);
      expect(find.byTooltip('复制'), findsNWidgets(2));

      // ListView 使用 reverse: true 防止切换模式跳动
      final list = tester.widget<ListView>(find.byType(ListView).first);
      expect(list.reverse, isTrue);

      // 点击底条回退能撤销最后一条用户消息并恢复草稿
      await tester.tap(find.byTooltip('回退'));
      await tester.pumpAndSettle();
      expect(app.anySessions.assistantSession.messages, isEmpty);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '测试用户消息',
      );
    });
  });

  group('Q1B: Android 手机端底部输入区定稿 (T-MDOCK-01~04)', () {
    testWidgets('上置遥测细条、左对齐 + 与添加图片、无完全访问、360px 窄屏不溢出', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final app = await _makeAppState();
      addTearDown(app.dispose);
      await app.anySessions.appendMessage(
        AnySessionStore.assistantId,
        AnyChatMessage(
          id: 'u-m1',
          role: 'user',
          content: '手机测试消息',
          timestamp: DateTime(2026, 12, 22, 0, 1),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: AiAssistantPage(appState: app, desktopLayout: false),
        ),
      );
      await tester.pumpAndSettle();

      // 彻底无「完全访问」胶囊
      expect(find.textContaining('完全访问'), findsNothing);
      // 助手模式隐藏左侧遥测数值，保留右侧「回退」
      expect(find.textContaining('tok/s'), findsNothing);
      expect(find.byTooltip('回退'), findsOneWidget);

      // 切到工作模式后显示上置遥测条
      await tester.tap(find.byTooltip('切到工作模式'));
      await tester.pumpAndSettle();
      expect(find.textContaining('完全访问'), findsNothing);
      final teleRect =
          tester.getRect(find.byKey(const ValueKey('any-mobile-tele-strip')));
      final inputRect =
          tester.getRect(find.byKey(const ValueKey('any-input-box')));
      expect(teleRect.bottom, lessThanOrEqualTo(inputRect.top));
      expect(find.textContaining('tok/s'), findsOneWidget);

      // 下行左对齐 + 与紧邻右侧「添加图片」
      final fileBtn = tester.getRect(find.byTooltip('添加文件'));
      final imgBtn = tester.getRect(find.byTooltip('添加图片'));
      expect(imgBtn.left, greaterThanOrEqualTo(fileBtn.right - 2));
      expect(fileBtn.left, greaterThanOrEqualTo(inputRect.left));
      expect(find.byTooltip('发送'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('MobileHome 弹软键盘自动隐藏底部 Tab 栏，收起后恢复', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);

      final app = await _makeAppState();
      addTearDown(app.dispose);

      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpWidget(MaterialApp(home: MobileHome(appState: app)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('nav-ai')), findsNothing);

      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('nav-ai')), findsOneWidget);
    });
  });

  group('Q2: 课表 3 要素去幻觉 + 18px 纯空白分隔 + 顶栏清理', () {
    test('sanitizeTeacher 与 ScheduleCourse.fromJson 清除考试/考查/— 幻觉', () {
      expect(sanitizeTeacher('考试'), '');
      expect(sanitizeTeacher('考查'), '');
      expect(sanitizeTeacher('必修'), '');
      expect(sanitizeTeacher('—'), '');
      expect(sanitizeTeacher('赵鹏m'), '赵鹏m');
      expect(sanitizeRoom('—'), '');
      expect(sanitizeRoom('莲4-112'), '莲4-112');

      final cleaned = ScheduleCourse.fromJson({
        'name': '大学物理',
        'weekday': 1,
        'start': 510,
        'end': 605,
        'room': '莲4-112',
        'teacher': '考试',
      })!;
      expect(cleaned.teacher, '');
      expect(cleaned.room, '莲4-112');
    });

    testWidgets('PC 课表无 × 按钮、18px 纯空白无文字、学期概览收进 ⋮、无 — 占位', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final app = await _makeAppState();
      addTearDown(app.dispose);
      await app.scheduleStore.seedCourses([
        ScheduleCourse(
          name: '大学物理A',
          weekday: 1,
          start: 510,
          end: 605,
          room: '莲4-112',
          teacher: '谢莹',
        ),
        ScheduleCourse(
          name: '形势与政策',
          weekday: 2,
          start: 870,
          end: 965,
          room: '莲4-140',
          teacher: '考试', // 脏数据应被自动洗掉且不显示 —
        ),
      ]);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SchedulePage(
              appState: app,
              embedded: true,
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 无关闭 × 按钮，无多余文字标签，无 —，无考试
      expect(find.byTooltip('关闭'), findsNothing);
      expect(find.textContaining('午间空白间隔'), findsNothing);
      expect(find.textContaining('傍晚空白间隔'), findsNothing);
      expect(find.text('—'), findsNothing);
      expect(find.text('考试'), findsNothing);
      expect(find.textContaining('手动设置的学期'), findsNothing);
      expect(find.textContaining('设置开学周一'), findsNothing);

      // 3 要素存在
      expect(find.text('大学物理A'), findsOneWidget);
      expect(find.text('谢莹'), findsOneWidget);
      expect(find.text('莲4-112'), findsOneWidget);

      // 两处 18px 纯空白分隔
      expect(
        tester.getSize(find.byKey(const ValueKey('schedule-gap-4'))).height,
        18.0,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('schedule-gap-8'))).height,
        18.0,
      );

      // ⋮ 菜单内收起学期概览
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      expect(find.textContaining('学期概览'), findsOneWidget);
    });

    testWidgets('手机端 360px 窄屏超长课名不挤掉教师与教室且无溢出', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final app = await _makeAppState();
      addTearDown(app.dispose);
      await app.scheduleStore.seedCourses([
        ScheduleCourse(
          name: '大数据技术原理与高等工程导论综合实战',
          weekday: 1,
          start: 510,
          end: 605,
          room: '莲4-511',
          teacher: '郝振',
        ),
      ]);

      await tester.pumpWidget(MaterialApp(home: SchedulePage(appState: app)));
      await tester.pumpAndSettle();
      expect(find.text('郝振'), findsOneWidget);
      expect(find.text('莲4-511'), findsOneWidget);
      final titleText = tester.widget<Text>(find.textContaining('大数据技术原理'));
      expect(titleText.maxLines, 1);
      expect(titleText.overflow, TextOverflow.ellipsis);
      expect(tester.takeException(), isNull);
    });
  });

  group('Q3: 教务导入搜索框 + A-Z 全国高校目录（无恢复默认钮）', () {
    testWidgets('默认河南工业大学且无恢复默认按钮；搜索与点击回填正常', (tester) async {
      tester.view.physicalSize = const Size(520, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final app = await _makeAppState();
      addTearDown(app.dispose);
      await tester.pumpWidget(
        MaterialApp(home: EduWebViewImportPage(appState: app)),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('恢复默认'), findsNothing);
      final urlField = tester.widget<TextField>(find.byType(TextField).first);
      expect(urlField.controller!.text, EduWebViewBridge.defaultUrl);
      expect(eduUniversityLetters, containsAll(['A', 'H', 'Z']));

      // 搜索「zzu」匹配郑州大学并点击回填
      await tester.enterText(find.byKey(const ValueKey('edu-univ-search')), 'zzu');
      await tester.pumpAndSettle();
      expect(find.text('郑州大学'), findsOneWidget);
      await tester.tap(find.text('郑州大学'));
      await tester.pumpAndSettle();
      expect(urlField.controller!.text, contains('zzu.edu.cn'));

      // 仍可手动编辑任意地址
      await tester.enterText(
        find.byType(TextField).first,
        'https://custom.edu.cn/jwxt',
      );
      await tester.pump();
      expect(urlField.controller!.text, 'https://custom.edu.cn/jwxt');
    });
  });

  group('Q4: 4 步事务锁防模式跳回 + 14px 字号', () {
    test('AnyConfigStore.setWorkMode 丢弃过期 epoch，拒绝倒灌', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final config = AnyConfigStore();
      addTearDown(config.dispose);
      await config.load();

      await config.setWorkMode(true, epoch: 1);
      await config.setWorkMode(false, epoch: 2);
      // 模拟旧 epoch 迟到请求
      final kept = await config.setWorkMode(true, epoch: 1);
      expect(kept, 2);
      expect(config.workMode, isFalse);
    });

    testWidgets('右上角模式胶囊 14px，切回助手模式静置 10 秒 0 回跳', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final app = await _makeAppState();
      addTearDown(app.dispose);
      await tester.pumpWidget(MaterialApp(home: AiAssistantPage(appState: app)));
      await tester.pumpAndSettle();

      final pillText = tester.widget<Text>(find.text('助手模式'));
      expect(pillText.style?.fontSize, 14.0);

      // 切到工作模式 -> 切回助手模式 -> 静置 10 秒验证 0 跳回
      await tester.tap(find.byTooltip('切到工作模式'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('工作模式'), findsOneWidget);
      expect(tester.widget<Text>(find.text('工作模式')).style?.fontSize, 14.0);

      await tester.tap(find.byTooltip('切到助手模式'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('助手模式'), findsOneWidget);

      // 静置 10 秒（分帧推进定时器）
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.text('助手模式'), findsOneWidget);
      expect(app.anyConfig.workMode, isFalse);
    });
  });

  group('Q5 & Q6: PC 收藏夹固定底区 + 双端移除聊天背景', () {
    testWidgets('PC 左栏自动迁移旧排序，收藏夹固定在 ··· 与 设置 正中间', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final app = await _makeAppState(prefs: {
        'local_file_drop.desktop.rail_order.v1': ['chats', 'favorites', 'ai'],
      });
      addTearDown(app.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: DesktopShell(appState: app),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('收藏夹'), findsOneWidget);
      final chatsY = tester.getTopLeft(find.byTooltip('消息')).dy;
      final moreY = tester.getTopLeft(find.byTooltip('更多')).dy;
      final favY = tester.getTopLeft(find.byTooltip('收藏夹')).dy;
      final settingsY = tester.getTopLeft(find.byTooltip('设置')).dy;
      expect(chatsY, lessThan(moreY));
      expect(moreY, lessThan(favY));
      expect(favY, lessThan(settingsY));
    });

    testWidgets('聊天设置已彻底移除「设置当前聊天背景」', (tester) async {
      final app = await _makeAppState();
      addTearDown(app.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              actions: [ChatMoreButton(appState: app, deviceId: 'dev-1')],
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('聊天设置'));
      await tester.pumpAndSettle();
      expect(find.text('查找聊天记录'), findsOneWidget);
      expect(find.text('缓存内容'), findsOneWidget);
      expect(find.text('清空聊天记录'), findsOneWidget);
      expect(find.text('设置当前聊天背景'), findsNothing);
    });
  });
}
