// v0.29 双端通用设置与 PC 远程桌面紧凑控件测试。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/widgets/clean_controls.dart';
import 'package:local_file_drop/models/transfer_models.dart';
import 'package:local_file_drop/pages/settings_page.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/remote_desktop_service.dart';
import 'package:local_file_drop/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAppState extends AppState {
  _FakeAppState(this._devices);

  final List<DiscoveredDevice> _devices;

  @override
  List<DiscoveredDevice> get devices => _devices;

  @override
  List<DiscoveredDevice> get onlineDevices =>
      _devices.where((d) => d.online && d.host.isNotEmpty).toList();
}

DiscoveredDevice _device(String id, String name, {required bool online}) {
  return DiscoveredDevice(
    device: TrustedDevice(
      id: id,
      name: name,
      publicKey: '$id-key',
      platform: 'android',
    ),
    host: online ? '192.168.1.20' : '',
    port: online ? 53317 : 0,
    lastSeen: online
        ? DateTime.now()
        : DateTime.now().subtract(const Duration(days: 1)),
  );
}

Finder _nativeDropdowns() => find.byWidgetPredicate(
      (widget) =>
          widget is DropdownButton ||
          widget is DropdownButtonHideUnderline ||
          widget is SegmentedButton,
    );

Future<AppState> _createSettingsApp() async {
  SharedPreferences.setMockInitialValues({});
  final app = AppState();
  final identity = await DeviceIdentity.generate('测试设备');
  app.identityService.identity = identity;
  return app;
}

Future<void> _pumpAt(
  WidgetTester tester,
  Size size,
  Widget child, {
  TargetPlatform? platform,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  if (platform != null) {
    debugCleanAndroidOverride = platform == TargetPlatform.android;
    addTearDown(() => debugCleanAndroidOverride = null);
  }
  await tester.pumpWidget(MaterialApp(
    theme: buildAppTheme(Brightness.light),
    home: Scaffold(body: child),
  ));
  await tester.pumpAndSettle();
}

Future<void> _dragAndroidUntil(
  WidgetTester tester,
  Finder target,
) async {
  final list = find.byKey(const ValueKey('settings-android-list'));
  for (var i = 0; i < 18; i++) {
    if (target.evaluate().isNotEmpty) return;
    await tester.drag(list, const Offset(0, -240));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }
  expect(target, findsOneWidget);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('PC 宽屏 1100×800 设置页零原生下拉，左侧 5 分类导航切换右侧单列列表', (tester) async {
    final app = await _createSettingsApp();
    addTearDown(app.dispose);
    await _pumpAt(
      tester,
      const Size(1100, 800),
      SettingsPage(appState: app),
    );

    expect(_nativeDropdowns(), findsNothing);

    // 152px 左侧分类导航 + 5 个分类。
    for (var i = 0; i < 5; i++) {
      expect(find.byKey(ValueKey('settings-nav-$i')), findsOneWidget);
    }
    expect(
      tester.getSize(find.byKey(const ValueKey('settings-nav-0'))).width,
      closeTo(152, 0.5),
    );
    final contentWidth =
        tester.getSize(find.byKey(const ValueKey('settings-pc-panel-0'))).width;
    expect(contentWidth, lessThanOrEqualTo(640.5));
    expect(contentWidth, greaterThan(500));

    // 默认是账号设备：本机资料 + 配对设备。
    expect(find.text('本机资料'), findsOneWidget);
    expect(find.text('本机配对码'), findsOneWidget);

    // 外观声音：主题/字体/字号/界面缩放/最大化放大 + 提示音。
    await tester.tap(find.byKey(const ValueKey('settings-nav-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-pc-panel-1')), findsOneWidget);
    for (final label in [
      '主题',
      '字体',
      '字号',
      '界面缩放',
      '最大化放大',
      '消息音效',
      '待办音效',
    ]) {
      expect(find.text(label), findsOneWidget, reason: '缺少设置项：$label');
    }
    expect(find.byKey(const ValueKey('theme-pill')), findsOneWidget);
    expect(find.byKey(const ValueKey('font-select')), findsOneWidget);

    // 选单触发器仍可正常选音效（桌面锚定浮层）。
    await tester.tap(find.byKey(const ValueKey('message-sound-select')));
    await tester.pumpAndSettle();
    expect(find.text('静音'), findsOneWidget);
    await tester.tap(find.text('静音'));
    await tester.pumpAndSettle();
    expect(app.messageSound, 'mute');
    expect(find.text('静音'), findsOneWidget);
    expect(_nativeDropdowns(), findsNothing);

    // 传输同步：接收 + 自动复制。
    await tester.tap(find.byKey(const ValueKey('settings-nav-2')));
    await tester.pumpAndSettle();
    for (final label in ['保存位置', '自动接收', '自动复制']) {
      expect(find.text(label), findsOneWidget, reason: '缺少设置项：$label');
    }

    // 窗口启动：开机自启/启动状态/窗口形态 + 截图热键。
    await tester.tap(find.byKey(const ValueKey('settings-nav-3')));
    await tester.pumpAndSettle();
    for (final label in ['开机自启', '窗口形态', '截图热键']) {
      expect(find.text(label), findsOneWidget, reason: '缺少设置项：$label');
    }

    // 关于原传：版本与检查更新。
    await tester.tap(find.byKey(const ValueKey('settings-nav-4')));
    await tester.pumpAndSettle();
    expect(find.textContaining('原传 v'), findsOneWidget);
    expect(find.text('检查更新'), findsOneWidget);

    expect(_nativeDropdowns(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android 390×844 设置页零原生下拉，4 组紧凑单列卡片无溢出', (tester) async {
    final app = await _createSettingsApp();
    addTearDown(app.dispose);
    await _pumpAt(
      tester,
      const Size(390, 844),
      SettingsPage(appState: app),
      platform: TargetPlatform.android,
    );

    expect(_nativeDropdowns(), findsNothing);

    // 顶部紧凑单行：头像 + 无框昵称 + 扫码 / 配对码。
    expect(find.text('扫码'), findsOneWidget);
    expect(find.text('配对码'), findsOneWidget);
    expect(find.text('账号与设备'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 外观与声音卡：右侧控件同一条右基准线，字体选单走底部半屏。
    await _dragAndroidUntil(tester, find.text('外观与声音'));
    expect(find.text('主题'), findsOneWidget);
    expect(find.text('字体'), findsOneWidget);
    expect(find.text('字号'), findsOneWidget);
    expect(find.text('消息音效'), findsOneWidget);
    expect(find.text('待办音效'), findsOneWidget);

    final themeRight =
        tester.getRect(find.byKey(const ValueKey('theme-pill'))).right;
    final fontRight =
        tester.getRect(find.byKey(const ValueKey('font-select'))).right;
    expect((themeRight - fontRight).abs(), lessThan(1.0));

    await tester.tap(find.byKey(const ValueKey('font-select')));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('微软雅黑'));
    await tester.pumpAndSettle();
    expect(app.fontFamilyNotifier.value, 'Microsoft YaHei UI');
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('微软雅黑'), findsOneWidget);

    // 传输与同步卡。
    await _dragAndroidUntil(tester, find.text('传输与同步'));
    await _dragAndroidUntil(tester, find.text('保存位置'));
    expect(find.text('保存位置'), findsOneWidget);
    expect(find.text('自动接收'), findsOneWidget);

    // 后台与关于卡。
    await _dragAndroidUntil(tester, find.text('后台与关于'));
    for (final label in [
      '开机自启',
      '免确认共享',
      '隐藏任务卡',
      '远程剪贴板',
      '远程读文件',
    ]) {
      await _dragAndroidUntil(tester, find.text(label));
      expect(find.text(label), findsOneWidget, reason: '缺少设置项：$label');
    }
    await _dragAndroidUntil(tester, find.text('检查更新'));
    expect(find.text('检查更新'), findsOneWidget);
    expect(_nativeDropdowns(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  group('RemoteDesktopPanel', () {
    late RemoteDesktopService host;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      host = RemoteDesktopService.instance;
      host.stop();
      host.error = null;
      await host.loadPrefs(force: true);
      host.legacyCursorMarker = false;
    });

    tearDown(() {
      host.stop();
      host.error = null;
      host.legacyCursorMarker = false;
    });

    testWidgets('540px 单张紧凑控制卡：零原生下拉、默认在线设备、画质胶囊、条件光标横幅', (tester) async {
      tester.view.physicalSize = const Size(1100, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final app = _FakeAppState([
        _device('off-1', '离线手机', online: false),
        _device('on-1', '在线手机', online: true),
        _device('on-2', '备用手机', online: true),
      ]);
      addTearDown(app.dispose);

      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(body: RemoteDesktopPanel(appState: app)),
      ));
      await tester.pumpAndSettle();

      expect(_nativeDropdowns(), findsNothing);

      final cardSize =
          tester.getSize(find.byKey(const ValueKey('remote-desktop-card')));
      expect(cardSize.width, lessThanOrEqualTo(540.5));
      expect(cardSize.width, greaterThan(400));

      // 默认自动选中在线设备，而不是离线设备。
      expect(find.text('在线手机'), findsOneWidget);
      expect(find.text('离线手机'), findsNothing);
      expect(find.text('未开启'), findsOneWidget);
      expect(find.text('普通权限'), findsOneWidget);
      expect(find.text('管理员重启'), findsOneWidget);

      // 默认 90Hz / 1080P。
      expect(host.targetFps, 90);
      expect(host.targetHeight, 1080);
      expect(find.text('90'), findsOneWidget);
      expect(find.text('1080P'), findsOneWidget);

      // 帧率 60 / 90 / 120 滑动胶囊。
      await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('remote-fps-pill')),
        matching: find.text('120'),
      ));
      await tester.pumpAndSettle();
      expect(host.targetFps, 120);
      await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('remote-fps-pill')),
        matching: find.text('60'),
      ));
      await tester.pumpAndSettle();
      expect(host.targetFps, 60);

      // 分辨率 720P / 1080P 滑动胶囊。
      await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('remote-resolution-pill')),
        matching: find.text('720P'),
      ));
      await tester.pumpAndSettle();
      expect(host.targetHeight, 720);
      expect(host.targetWidth, 1280);
      await tester.tap(find.descendant(
        of: find.byKey(const ValueKey('remote-resolution-pill')),
        matching: find.text('1080P'),
      ));
      await tester.pumpAndSettle();
      expect(host.targetHeight, 1080);

      // 授权设备通过 CleanSelectTrigger 浮层切换。
      await tester.tap(find.byKey(const ValueKey('remote-device-select')));
      await tester.pumpAndSettle();
      expect(find.text('备用手机'), findsOneWidget);
      await tester.tap(find.text('备用手机'));
      await tester.pumpAndSettle();
      expect(find.text('备用手机'), findsOneWidget);
      expect(host.lastDeviceId, 'on-2');

      // 旧版光标横幅只在存在标记时出现。
      expect(find.byKey(const ValueKey('legacy-cursor-banner')), findsNothing);
      expect(find.byKey(const ValueKey('legacy-cursor-restore')), findsNothing);
      host.legacyCursorMarker = true;
      await host.setTargetFps(90);
      await tester.pumpAndSettle();
      expect(
          find.byKey(const ValueKey('legacy-cursor-banner')), findsOneWidget);
      expect(
          find.byKey(const ValueKey('legacy-cursor-restore')), findsOneWidget);
      host.legacyCursorMarker = false;
      await host.setTargetFps(60);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('legacy-cursor-banner')), findsNothing);

      // 克制的小号手动恢复入口仍在。
      expect(find.byKey(const ValueKey('cursor-manual-help')), findsOneWidget);
      expect(find.text('光标异常恢复'), findsOneWidget);

      expect(_nativeDropdowns(), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
