// v0.29 M1 模块一验收测试：
// ① 全局纯平黑白灰主题：PC 深浅色 accent / accentFill / onAccent 无橙色且高对比；
// ② SequentialPaneSwitcher：90ms 退场卸载 + 180ms 淡入归位，任意时刻不同时挂载新旧页，
//    支持快速连点与减弱动画；
// ③ DesktopShell 左栏：普通点击与 ≤6px 抖动点击稳定切页，长按 350ms 可拖拽重排；
// ④ MobileHome：底栏 3 Tab 固定，切换带 120ms 纯淡入且保留各 Tab 状态。
import 'dart:ui' show PointerDeviceKind;

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/gestures.dart' show DeviceGestureSettings;
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/pages/desktop_shell.dart';
import 'package:local_file_drop/pages/mobile_home.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:local_file_drop/theme/app_motion.dart';
import 'package:local_file_drop/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<AppState> _createAppState() async {
  SharedPreferences.setMockInitialValues({});
  final app = AppState();
  final identity = await DeviceIdentity.generate('测试电脑');
  app.identityService.identity = identity;
  final scheduleStore = ScheduleStore(localDeviceId: identity.id);
  await scheduleStore.load();
  await app.pluginRegistry.load();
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
  await app.anyConfig.load();
  await app.anySessions.load();
  await app.draftStore.load();
  return app;
}

void _desktopViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void _phoneViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

bool _shows(String text) => find.text(text).evaluate().isNotEmpty;

Widget _pane(String label) => Container(
      key: ValueKey(label),
      color: const Color(0xFFFAFAFA),
      alignment: Alignment.center,
      child: Text(label),
    );

double _paneOpacity(WidgetTester tester) {
  final opacity = tester.widget<Opacity>(find
      .descendant(
        of: find.byType(SequentialPaneSwitcher),
        matching: find.byType(Opacity),
      )
      .first);
  return opacity.opacity;
}

double _paneTranslateY(WidgetTester tester) {
  final transform = tester.widget<Transform>(find
      .descendant(
        of: find.byType(SequentialPaneSwitcher),
        matching: find.byType(Transform),
      )
      .first);
  return transform.transform.storage[13];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('① 全局纯平黑白灰主题', () {
    testWidgets('PC 深浅主题 accent / accentFill / onAccent 无橙色且高对比',
        (tester) async {
      const orangeLight = Color(0xFFC96442);
      const orangeDark = Color(0xFFD97757);

      late BuildContext darkContext;
      await tester.pumpWidget(Theme(
        data: buildAppTheme(Brightness.dark),
        child: Builder(builder: (context) {
          darkContext = context;
          return const SizedBox.shrink();
        }),
      ));
      expect(darkContext.isDark, isTrue);
      expect(darkContext.canvas, const Color(0xFF191919));
      expect(darkContext.surface, const Color(0xFF1F1F1F));
      expect(darkContext.line, const Color(0xFF333333));
      expect(darkContext.chip, const Color(0xFF2A2A28));
      expect(darkContext.chipHover, const Color(0xFF353532));
      expect(darkContext.accent, const Color(0xFFF2F1ED));
      expect(darkContext.accentFill, const Color(0xFFF2F1ED));
      expect(darkContext.onAccent, const Color(0xFF141413));
      expect(darkContext.accent, isNot(orangeLight));
      expect(darkContext.accent, isNot(orangeDark));
      expect(_contrastRatio(darkContext.accentFill, darkContext.onAccent),
          greaterThan(7));
      final darkTheme = Theme.of(darkContext);
      expect(darkTheme.colorScheme.primary, const Color(0xFFF2F1ED));
      expect(darkTheme.colorScheme.onPrimary, const Color(0xFF141413));

      late BuildContext lightContext;
      await tester.pumpWidget(Theme(
        data: buildAppTheme(Brightness.light),
        child: Builder(builder: (context) {
          lightContext = context;
          return const SizedBox.shrink();
        }),
      ));
      expect(lightContext.isDark, isFalse);
      expect(lightContext.canvas, const Color(0xFFFFFFFF));
      expect(lightContext.surface, const Color(0xFFFAFAFA));
      expect(lightContext.line, const Color(0xFFE8E8E8));
      expect(lightContext.chip, const Color(0xFFF0F0ED));
      expect(lightContext.chipHover, const Color(0xFFE5E5E0));
      expect(lightContext.accent, const Color(0xFF1C1B18));
      expect(lightContext.accentFill, const Color(0xFF1C1B18));
      expect(lightContext.onAccent, const Color(0xFFFFFFFF));
      expect(lightContext.accent, isNot(orangeLight));
      expect(lightContext.accent, isNot(orangeDark));
      expect(_contrastRatio(lightContext.accentFill, lightContext.onAccent),
          greaterThan(7));
      final lightTheme = Theme.of(lightContext);
      expect(lightTheme.colorScheme.primary, const Color(0xFF1C1B18));
      expect(lightTheme.colorScheme.onPrimary, const Color(0xFFFFFFFF));
      expect(tester.takeException(), isNull);
    });
  });

  group('② SequentialPaneSwitcher 零重叠序列切页', () {
    testWidgets('90ms 退场卸载后再 180ms 淡入归位，全程不并存新旧页',
        (tester) async {
      final mode = ValueNotifier<int>(0);
      addTearDown(mode.dispose);
      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: ValueListenableBuilder<int>(
            valueListenable: mode,
            builder: (context, value, _) =>
                SequentialPaneSwitcher(child: _pane('page-$value')),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(_shows('page-0'), isTrue);
      expect(_shows('page-1'), isFalse);
      expect(_paneOpacity(tester), closeTo(1.0, 1e-6));
      expect(_paneTranslateY(tester), closeTo(0.0, 1e-6));

      mode.value = 1;
      await tester.pump();
      // 0ms：只挂载旧页，从 opacity 1 / translateY 0 开始退场。
      expect(_shows('page-0'), isTrue);
      expect(_shows('page-1'), isFalse);
      expect(_paneOpacity(tester), closeTo(1.0, 1e-6));
      expect(_paneTranslateY(tester), closeTo(0.0, 1e-6));

      await tester.pump(const Duration(milliseconds: 45));
      expect(_shows('page-0'), isTrue);
      expect(_shows('page-1'), isFalse);
      expect(_paneOpacity(tester), inExclusiveRange(0.0, 1.0));
      expect(_paneTranslateY(tester), inExclusiveRange(-4.0, 0.0));

      // 逐帧推进到完全稳定：任何时刻都不同时出现新旧两页文字。
      var sawNew = false;
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 15));
        expect(_shows('page-0') && _shows('page-1'), isFalse);
        if (_shows('page-1')) sawNew = true;
      }
      await tester.pumpAndSettle();
      expect(sawNew, isTrue);
      expect(_shows('page-1'), isTrue);
      expect(_shows('page-0'), isFalse);
      expect(_paneOpacity(tester), closeTo(1.0, 1e-6));
      expect(_paneTranslateY(tester), closeTo(0.0, 1e-6));
      expect(tester.takeException(), isNull);
    });

    testWidgets('新页从 translateY 6px / opacity 0 入场并在 180ms 内归位',
        (tester) async {
      final mode = ValueNotifier<int>(0);
      addTearDown(mode.dispose);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<int>(
            valueListenable: mode,
            builder: (context, value, _) =>
                SequentialPaneSwitcher(child: _pane('p-$value')),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      mode.value = 1;
      await tester.pump();
      // 等旧页退场完成，直到新页第一次挂载。
      for (var i = 0; i < 12 && !_shows('p-1'); i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(_shows('p-1'), isTrue);
      expect(_shows('p-0'), isFalse);
      expect(_paneTranslateY(tester), closeTo(6.0, 0.0001));
      expect(_paneOpacity(tester), closeTo(0.0, 0.05));

      await tester.pump(const Duration(milliseconds: 60));
      expect(_paneOpacity(tester), inExclusiveRange(0.0, 1.0));
      expect(_paneTranslateY(tester), inExclusiveRange(0.0, 6.0));

      await tester.pump(const Duration(milliseconds: 140));
      await tester.pump();
      expect(_paneOpacity(tester), closeTo(1.0, 1e-6));
      expect(_paneTranslateY(tester), closeTo(0.0, 1e-6));
      expect(tester.takeException(), isNull);
    });

    testWidgets('快速连续切换多个目标只落到最新页且全程不并存', (tester) async {
      final mode = ValueNotifier<int>(0);
      addTearDown(mode.dispose);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<int>(
            valueListenable: mode,
            builder: (context, value, _) =>
                SequentialPaneSwitcher(child: _pane('fast-$value')),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      final targets = [1, 2, 3, 4];
      for (final target in targets) {
        mode.value = target;
        await tester.pump();
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 10));
          for (var page = 0; page <= target; page++) {
            if (!_shows('fast-$page')) continue;
            for (var other = 0; other <= target; other++) {
              if (other == page) continue;
              expect(_shows('fast-$other'), isFalse,
                  reason: 'page $page 与 page $other 不应同时挂载');
            }
          }
        }
      }
      await tester.pumpAndSettle();
      expect(_shows('fast-4'), isTrue);
      for (final page in [0, 1, 2, 3]) {
        expect(_shows('fast-$page'), isFalse);
      }
      expect(_paneOpacity(tester), closeTo(1.0, 1e-6));
      expect(_paneTranslateY(tester), closeTo(0.0, 1e-6));
      expect(tester.takeException(), isNull);
    });

    testWidgets('减弱动画时瞬间切换', (tester) async {
      final mode = ValueNotifier<int>(0);
      addTearDown(mode.dispose);
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Scaffold(
            body: ValueListenableBuilder<int>(
              valueListenable: mode,
              builder: (context, value, _) =>
                  SequentialPaneSwitcher(child: _pane('reduce-$value')),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      mode.value = 1;
      await tester.pump();
      expect(_shows('reduce-0'), isFalse);
      expect(_shows('reduce-1'), isTrue);
      expect(_paneOpacity(tester), closeTo(1.0, 1e-6));
      expect(_paneTranslateY(tester), closeTo(0.0, 1e-6));
      expect(tester.takeException(), isNull);
    });
  });

  group('③ DesktopShell 左栏长按排序防吞点击', () {
    testWidgets('普通点击与 ≤6px 抖动点击稳定切页', (tester) async {
      _desktopViewport(tester);
      final app = await _createAppState();
      addTearDown(app.dispose);
      await app.pluginRegistry.ensureAdded(const ['downloads', 'remote']);

      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        builder: (context, child) => MediaQuery(
          // 模拟真实 Windows SM_CXDRAG=4.0 鼠标 slop，防止测试环境 18px 掩盖抖动吞点击。
          data: MediaQuery.of(context).copyWith(
            gestureSettings: const DeviceGestureSettings(touchSlop: 4.0),
          ),
          child: child!,
        ),
        home: DesktopShell(appState: app),
      ));
      await tester.pumpAndSettle();
      expect(find.text('消息'), findsOneWidget);

      Future<void> jitterTap(String tooltip, Offset delta) async {
        final center = tester.getCenter(find.byTooltip(tooltip));
        final gesture = await tester.startGesture(
          center,
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump(const Duration(milliseconds: 20));
        await gesture.moveBy(delta);
        await tester.pump(const Duration(milliseconds: 20));
        await gesture.up();
        await tester.pumpAndSettle();
      }

      // 普通点击（包在 LongPressDraggable 里的 Any 入口）。
      await tester.tap(find.byTooltip('Any'));
      await tester.pumpAndSettle();
      expect(find.text('去配置模型'), findsOneWidget);
      expect(find.text('消息'), findsNothing);

      // 5px 微抖动点击「消息」：在真实 Windows 4px slop 下依然稳定切页。
      await jitterTap('消息', const Offset(5, 0));
      expect(find.text('消息'), findsOneWidget);
      expect(find.text('去配置模型'), findsNothing);

      // 斜向 (+3, +3) ≈ 4.24px 抖动点击非拖拽「设置」与拖拽「Any」：全部触发 onTap。
      await jitterTap('设置', const Offset(3, 3));
      expect(find.text('账号设备'), findsOneWidget);
      expect(find.text('消息'), findsNothing);

      await jitterTap('Any', const Offset(4, 4));
      expect(find.text('去配置模型'), findsOneWidget);
      expect(find.text('账号设备'), findsNothing);

      // 再普通点击「消息」返回会话列表。
      await tester.tap(find.byTooltip('消息'));
      await tester.pumpAndSettle();
      expect(find.text('消息'), findsOneWidget);
      expect(find.text('去配置模型'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('长按 ≥350ms 触发左栏纵向拖拽重排', (tester) async {
      _desktopViewport(tester);
      final app = await _createAppState();
      addTearDown(app.dispose);
      await app.pluginRegistry.ensureAdded(const ['downloads', 'remote']);

      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: DesktopShell(appState: app),
      ));
      await tester.pumpAndSettle();

      final remote = find.byTooltip('远程桌面');
      final any = find.byTooltip('Any');
      expect(remote, findsOneWidget);
      expect(any, findsOneWidget);
      expect(tester.getCenter(remote).dy, greaterThan(tester.getCenter(any).dy));

      final gesture = await tester.startGesture(
        tester.getCenter(remote),
        kind: PointerDeviceKind.mouse,
      );
      // 长按等待超过 350ms，随后拖动到 Any 上方。
      await tester.pump(const Duration(milliseconds: 360));
      await gesture.moveBy(const Offset(0, -18));
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.moveTo(tester.getCenter(any));
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(tester.getCenter(remote).dy, lessThan(tester.getCenter(any).dy));
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList('local_file_drop.desktop.rail_order.v1');
      expect(saved, isNotNull);
      expect(saved!.indexOf('plugin:remote'), greaterThanOrEqualTo(0));
      expect(saved.indexOf('plugin:remote'), lessThan(saved.indexOf('ai')));

      // 重排后普通点击仍可正常切页。
      await tester.tap(find.byTooltip('Any'));
      await tester.pumpAndSettle();
      expect(find.text('去配置模型'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('④ MobileHome 底栏 3 Tab 120ms 纯淡入', () {
    testWidgets('3 栏固定、切换带 120ms 淡入且各 Tab 状态保留', (tester) async {
      _phoneViewport(tester);
      final app = await _createAppState();
      addTearDown(app.dispose);

      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: MobileHome(appState: app),
      ));
      await tester.pumpAndSettle();

      final bar = find.byKey(const ValueKey('mobile-bottom-bar'));
      expect(bar, findsOneWidget);
      expect(find.descendant(of: bar, matching: find.text('首页')), findsOneWidget);
      expect(find.descendant(of: bar, matching: find.text('Any')), findsOneWidget);
      expect(find.descendant(of: bar, matching: find.text('设置')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(MobileTabFadeSwitcher),
          matching: find.byType(IndexedStack),
        ),
        findsOneWidget,
      );

      FadeTransition outerFade() => tester.widget<FadeTransition>(find
          .descendant(
            of: find.byType(MobileTabFadeSwitcher),
            matching: find.byType(FadeTransition),
          )
          .first);
      expect(outerFade().opacity.value, closeTo(1.0, 1e-6));

      // 先切到 Any 并输入草稿，用于验证切换 Tab 后状态保留。
      await tester.tap(find.byKey(const ValueKey('nav-ai')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '草稿保留');
      await tester.pump();

      // 切到设置：0ms 旧 Tab 立即隐藏（不叠字），新 Tab 从透明开始 120ms 淡入。
      await tester.tap(find.byKey(const ValueKey('nav-settings')));
      await tester.pump();
      expect(find.text('主题'), findsOneWidget);
      expect(find.text('去配置模型'), findsNothing);
      expect(outerFade().opacity.value, lessThan(0.05));

      await tester.pump(const Duration(milliseconds: 60));
      final mid = outerFade().opacity.value;
      expect(mid, inExclusiveRange(0.0, 1.0));

      await tester.pump(const Duration(milliseconds: 70));
      expect(outerFade().opacity.value, closeTo(1.0, 1e-6));
      expect(find.text('主题'), findsOneWidget);
      expect(tester.getSize(find.text('主题')).width, greaterThan(10));

      // 切回首页，再切回 Any：之前输入的草稿仍在，说明 IndexedStack 未被销毁。
      await tester.tap(find.byKey(const ValueKey('nav-home')));
      await tester.pumpAndSettle();
      expect(find.text('主题'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('nav-ai')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<EditableText>(find.byType(EditableText).first).controller.text,
        '草稿保留',
      );
      expect(find.descendant(of: bar, matching: find.text('首页')), findsOneWidget);
      expect(find.descendant(of: bar, matching: find.text('Any')), findsOneWidget);
      expect(find.descendant(of: bar, matching: find.text('设置')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
