import 'dart:ui' show PointerDeviceKind;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/pages/desktop_shell.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/plugin_registry.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<AppState> _createAppState({
  List<PluginDescriptor>? catalog,
}) async {
  SharedPreferences.setMockInitialValues({});
  final appState = AppState(pluginCatalog: catalog);
  final identity = await DeviceIdentity.generate('测试电脑');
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
  return appState;
}

void _desktopViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Windows 左栏鼠标可跨插件和固定入口拖动', (tester) async {
    _desktopViewport(tester);
    final app = await _createAppState();
    addTearDown(app.dispose);
    await app.pluginRegistry.ensureAdded(const ['downloads', 'remote']);
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: DesktopShell(appState: app)));
    await tester.pumpAndSettle();
    final a = find.byTooltip('远程桌面');
    final b = find.byTooltip('Any');
    final start = tester.getCenter(a);
    final end = tester.getCenter(b);
    final gesture =
        await tester.startGesture(start, kind: PointerDeviceKind.mouse);
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    await gesture.moveTo(end);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getCenter(a).dy, lessThan(tester.getCenter(b).dy));
  });

  testWidgets('Windows 左栏独立 Any 入口、无密码箱入口，缺少配置明确提示', (tester) async {
    _desktopViewport(tester);
    FlutterSecureStorage.setMockInitialValues({});
    final appState = await _createAppState();
    addTearDown(appState.dispose);
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: DesktopShell(appState: appState)));
    await tester.pumpAndSettle();
    expect(find.byTooltip('密码箱'), findsNothing);
    await tester.tap(find.byTooltip('Any'));
    await tester.pumpAndSettle();
    expect(find.text('去配置模型'), findsOneWidget);
  });

  testWidgets('Windows 左栏：「更多」承载插件面板，添加后默认进左栏，支持点击卡片、双向小眼睛与更多打开',
      (tester) async {
    _desktopViewport(tester);
    final appState = await _createAppState();
    addTearDown(appState.dispose);
    // 网盘下载 / 远程桌面已插件化：真实启动时由 AppState.init 补进左栏，这里模拟同一效果。
    await appState.pluginRegistry.ensureAdded(const ['downloads', 'remote']);

    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: DesktopShell(appState: appState)));
    await tester.pumpAndSettle();

    // 左栏入口：网盘下载与远程桌面作为插件出现在「插件」入口下面。
    expect(find.byTooltip('网盘下载'), findsOneWidget);
    expect(find.byTooltip('远程桌面'), findsOneWidget);
    expect(find.byTooltip('插件'), findsNothing);
    expect(tester.getTopLeft(find.byTooltip('远程桌面')).dy,
        lessThan(tester.getTopLeft(find.byTooltip('更多')).dy));
    // 还没添加课表：左栏没有课表图标、保留「更多」。
    expect(find.byTooltip('课表'), findsNothing);
    expect(find.byTooltip('更多'), findsOneWidget);

    // 点「更多」→ 管理面板；可添加里有课表。
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('可添加'), findsOneWidget);
    // 网盘下载 / 远程桌面默认已在列表里，不再显示「还没有添加插件」。
    expect(find.textContaining('还没有添加插件'), findsNothing);
    expect(appState.pluginRegistry.isAdded('downloads'), isTrue);
    expect(appState.pluginRegistry.isAdded('remote'), isTrue);
    await tester.tap(find.text('课表'));
    await tester.pumpAndSettle();
    expect(appState.pluginRegistry.isAdded('schedule'), isTrue);
    expect(appState.pluginRegistry.isShown('schedule'), isTrue);
    // 新添加的插件默认显示在左栏（另有网盘下载 / 远程桌面两个默认插件）。
    expect(find.byTooltip('课表'), findsOneWidget);
    expect(find.text('显示在左栏'), findsNWidgets(3));

    // 在插件管理页直接点击卡片即可打开课表插件（v0.26 已移除顶栏无用关闭按钮）。
    await tester.tap(find.byKey(const ValueKey('plugin-schedule')));
    await tester.pumpAndSettle();
    expect(find.textContaining('还没有课表'), findsOneWidget);
    expect(find.text('今明'), findsNothing);
    expect(find.byTooltip('关闭'), findsNothing);
    await tester.tap(find.byTooltip('更多').first);
    await tester.pumpAndSettle();

    // 点左栏课表图标 → 直接是整周网格视图；T46 已把"今明"切换删掉。
    await tester.tap(find.byTooltip('课表'));
    await tester.pumpAndSettle();
    expect(find.textContaining('还没有课表'), findsOneWidget);
    expect(find.byTooltip('关闭'), findsNothing);
    // 点左栏「更多」回到插件管理面板。
    await tester.tap(find.byTooltip('更多').first);
    await tester.pumpAndSettle();
    expect(find.text('待办'), findsOneWidget); // 仍可添加第二个插件
    expect(find.byKey(const ValueKey('plugin-eye-schedule')), findsOneWidget);

    // 点小眼睛移进「更多」：左栏不再常驻图标，但「更多」出现，且能从里面打开。
    await tester.tap(find.byKey(const ValueKey('plugin-eye-schedule')));
    await tester.pumpAndSettle();
    expect(appState.pluginRegistry.isAdded('schedule'), isTrue);
    expect(appState.pluginRegistry.isShown('schedule'), isFalse);
    expect(find.byTooltip('课表'), findsNothing);
    expect(find.byTooltip('更多'), findsOneWidget);
    expect(find.text('已隐藏到「更多」'), findsOneWidget);

    // 再次点击小眼睛即可恢复显示在左栏（双向可切换）。
    await tester.tap(find.byKey(const ValueKey('plugin-eye-schedule')));
    await tester.pumpAndSettle();
    expect(appState.pluginRegistry.isShown('schedule'), isTrue);
    expect(find.byTooltip('课表'), findsOneWidget);
    expect(find.byTooltip('更多'), findsOneWidget);

    // 再移回「更多」后从「更多」菜单打开。
    await tester.tap(find.byKey(const ValueKey('plugin-eye-schedule')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenuItem<String>), findsNothing);
    await tester.tap(find.text('课表').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('还没有课表'), findsOneWidget);
  });

  testWidgets('Windows 左栏按用户排序显示多个可见插件，隐藏的进「更多」', (tester) async {
    _desktopViewport(tester);
    const catalog = [
      PluginDescriptor(id: 'schedule', name: '课表'),
      PluginDescriptor(id: 'notes', name: '笔记'),
      PluginDescriptor(id: 'timer', name: '计时'),
    ];
    final appState = await _createAppState(catalog: catalog);
    addTearDown(appState.dispose);
    final registry = appState.pluginRegistry;
    for (final id in ['schedule', 'notes', 'timer']) {
      await registry.add(id);
    }
    await registry.reorder(2, 0); // 计时, 课表, 笔记
    await registry.setShown('notes', false); // 笔记 → 更多

    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: DesktopShell(appState: appState)));
    await tester.pumpAndSettle();

    expect(find.byTooltip('计时'), findsOneWidget);
    expect(find.byTooltip('课表'), findsOneWidget);
    expect(find.byTooltip('笔记'), findsNothing);
    expect(tester.getTopLeft(find.byTooltip('课表')).dy,
        greaterThan(tester.getTopLeft(find.byTooltip('计时')).dy));
    expect(find.byTooltip('更多'), findsOneWidget);

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    expect(find.text('笔记'), findsOneWidget);
  });
}
