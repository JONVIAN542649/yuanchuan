// v0.28 M2 (T-UI-01~03) 验收测试：
// 1. PC 底条严格右对齐（助理 / 工作模式）。
// 2. 桌面端切到工作模式自动展开左侧会话栏，手动按钮仍可收起。
// 3. Curve B（300ms）动效系统全程无断言 / 过冲异常。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/pages/ai_assistant_page.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:local_file_drop/theme/app_motion.dart';
import 'package:local_file_drop/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('T-UI-01: PC 底条严格右对齐', () {
    testWidgets('助理模式与工作模式下 modelPill 紧贴输入框右边缘', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final app = await _createAppState(workMode: false);
      addTearDown(app.dispose);

      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: AiAssistantPage(appState: app, desktopLayout: true),
      ));
      await tester.pumpAndSettle();

      void expectRightAligned() {
        final inputBoxFinder =
            find.byKey(const ValueKey('any-input-box'));
        final inputBox = tester.getRect(inputBoxFinder);
        final bottomStrip =
            tester.getRect(find.byKey(const ValueKey('any-bottom-strip')));
        final cardVisual = tester.getRect(
          find
              .descendant(
                of: inputBoxFinder,
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        final pillFinder = find
            .ancestor(
              of: find.textContaining('选择模型'),
              matching: find.byType(TextButton),
            )
            .first;
        final pill = tester.getRect(pillFinder);

        // 底条与输入卡片同宽、左右边界一致。
        expect(bottomStrip.width, closeTo(inputBox.width, 0.5));
        expect(bottomStrip.left, closeTo(inputBox.left, 0.5));
        // 模型胶囊右缘与输入卡片视觉右缘精确对齐（差值 < 0.5 逻辑像素）。
        expect((pill.right - cardVisual.right).abs(), closeTo(0, 0.5));
      }

      // 助理模式：底条左组（访问胶囊）靠左，模型胶囊贴输入框右边缘。
      for (final width in const [1200.0, 1440.0, 900.0]) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpAndSettle();
        expect(find.byTooltip('回退'), findsNothing);
        expectRightAligned();
        expect(tester.takeException(), isNull);
      }

      // 工作模式：[↩ 回退 + modelPill] 同样贴输入框右边缘，回退与胶囊顺序/间距不变。
      await tester.tap(find.byTooltip('切到工作模式'));
      await tester.pumpAndSettle();
      expect(find.text('回退'), findsOneWidget);
      for (final width in const [1200.0, 1440.0, 900.0]) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpAndSettle();
        expectRightAligned();
        final rewindRect = tester.getRect(find.byTooltip('回退'));
        final pillRect = tester.getRect(
          find
              .ancestor(
                of: find.textContaining('选择模型'),
                matching: find.byType(TextButton),
              )
              .first,
        );
        expect(rewindRect.left, lessThan(pillRect.left));
        expect(pillRect.left - rewindRect.right, closeTo(6, 0.5));
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('T-UI-02: 切换工作模式自动展开左侧会话栏', () {
    testWidgets('助手 -> 工作自动展开；手动按钮可收起；切回助手平滑收起',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final app = await _createAppState(workMode: false);
      addTearDown(app.dispose);
      await app.anySessions.setExpanded(false);

      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: AiAssistantPage(appState: app, desktopLayout: true),
      ));
      await tester.pumpAndSettle();
      expect(app.anySessions.expanded, isFalse);
      expect(find.text('新建对话'), findsNothing);

      await tester.tap(find.byTooltip('切到工作模式'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
      expect(app.anySessions.expanded, isTrue);
      // 左侧会话栏展开后能看到侧栏里的「新建对话」列表项。
      expect(find.text('新建对话'), findsOneWidget);

      // 手动收起按钮仍正常生效。
      await tester.tap(find.byTooltip('工作对话列表'));
      await tester.pumpAndSettle();
      expect(app.anySessions.expanded, isFalse);
      expect(find.text('新建对话'), findsNothing);

      // 再次手动展开后切回助手模式：侧栏平滑收起，不抛异常。
      await tester.tap(find.byTooltip('工作对话列表'));
      await tester.pumpAndSettle();
      expect(app.anySessions.expanded, isTrue);
      await tester.tap(find.byTooltip('切到助手模式'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
      expect(find.text('新建对话'), findsNothing);
      expect(app.anyConfig.workMode, isFalse);
    });
  });

  group('T-UI-03: Curve B 300ms 统一动效系统', () {
    test('Curve B 常量：位移曲线 300ms，透明度曲线严格在 0..1 内', () {
      expect(kMotionDuration, const Duration(milliseconds: 300));
      expect(kMotionCurve, isA<Cubic>());
      expect(kMotionOpacityCurve, isA<Cubic>());
      for (var i = 0; i <= 100; i++) {
        final v = kMotionOpacityCurve.transform(i / 100);
        expect(v, greaterThanOrEqualTo(0.0));
        expect(v, lessThanOrEqualTo(1.0));
      }
      expect(kMotionCurve.transform(0.0), closeTo(0.0, 1e-6));
      expect(kMotionCurve.transform(1.0), closeTo(1.0, 1e-6));
    });

    testWidgets('MotionPressable、showMotionDialog、motionPageRoute 全程无异常',
        (tester) async {
      var taps = 0;
      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  MotionPressable(
                    key: const ValueKey('motion-pressable'),
                    onTap: () => taps++,
                    child: const Padding(
                      padding: EdgeInsets.all(12),
                      child: Text('按压按钮'),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('open-motion-dialog'),
                    onPressed: () => showMotionDialog<void>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('动效弹窗'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('关闭'),
                          ),
                        ],
                      ),
                    ),
                    child: const Text('打开动效弹窗'),
                  ),
                  TextButton(
                    key: const ValueKey('open-motion-page'),
                    onPressed: () => Navigator.push(
                      context,
                      motionPageRoute<void>(
                        context,
                        builder: (_) => const Scaffold(
                          body: Center(child: Text('动效新页面')),
                        ),
                      ),
                    ),
                    child: const Text('打开动效页面'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      // 按压反馈：按下 / 松开逐帧推进，不出现越界断言。
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('motion-pressable'))),
      );
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      expect(taps, 1);
      expect(tester.takeException(), isNull);

      // 动效弹窗：过渡逐帧推进，不出现透明度过冲。
      await tester.tap(find.byKey(const ValueKey('open-motion-dialog')));
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
      }
      await tester.pumpAndSettle();
      expect(find.text('动效弹窗'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.text('动效弹窗'), findsNothing);
      expect(tester.takeException(), isNull);

      // 动效页面路由：打开 / 返回同样干净。
      await tester.tap(find.byKey(const ValueKey('open-motion-page')));
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
      }
      await tester.pumpAndSettle();
      expect(find.text('动效新页面'), findsOneWidget);
      Navigator.of(tester.element(find.text('动效新页面'))).pop();
      await tester.pumpAndSettle();
      expect(find.text('动效新页面'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('disableAnimations 时动效时长归零且不抛异常', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Builder(
            builder: (context) {
              expect(motionDurationOf(context), Duration.zero);
              return Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () => showMotionDialog<void>(
                      context: context,
                      builder: (_) => const AlertDialog(
                        title: Text('减弱动画弹窗'),
                      ),
                    ),
                    child: const Text('打开'),
                  ),
                ),
              );
            },
          ),
        ),
      ));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.text('减弱动画弹窗'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

Future<AppState> _createAppState({bool workMode = false}) async {
  final app = AppState();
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
