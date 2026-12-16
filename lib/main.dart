// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
// 桌面端给无边框的悬浮条/小窗补上 8px 透明缩放手柄。
// ignore: deprecated_member_use
import 'package:window_manager/legacy.dart' show DragToResizeArea;

import 'pages/floating_bar.dart';
import 'pages/desktop_shell.dart';
import 'pages/mobile_home.dart';
import 'pages/quick_panel.dart';
import 'pages/screenshot_overlay.dart';
import 'services/app_state.dart';
import 'services/update_service.dart';
import 'theme/app_theme.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  final startInFloatingBar = args
      .any((argument) => argument == '--floating' || argument == '/floating');
  updateFailedOnLaunch = args.contains('--update-failed');
  for (final argument in args) {
    if (argument.startsWith('--updated-from=')) {
      updatedFromVersion = argument.substring('--updated-from='.length);
    }
  }
  UpdateService.cleanupAfterUpdate();
  final startSilent =
      args.any((argument) => argument == '--silent' || argument == '/silent');
  runApp(YuanChuanApp(
    startInFloatingBar: startInFloatingBar,
    startSilent: startSilent,
  ));
}

class YuanChuanApp extends StatefulWidget {
  const YuanChuanApp({
    required this.startInFloatingBar,
    this.startSilent = false,
    super.key,
  });

  final bool startInFloatingBar;
  final bool startSilent;

  @override
  State<YuanChuanApp> createState() => _YuanChuanAppState();
}

class _YuanChuanAppState extends State<YuanChuanApp> {
  late final AppState appState;

  @override
  void initState() {
    super.initState();
    appState = AppState(
      startInFloatingBar: widget.startInFloatingBar,
      startSilent: widget.startSilent,
    )..init();
  }

  @override
  void dispose() {
    appState.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: appState.themeModeNotifier,
      builder: (context, themeMode, _) => ValueListenableBuilder<String?>(
      valueListenable: appState.fontFamilyNotifier,
      builder: (context, fontFamily, _) => ValueListenableBuilder<double>(
      valueListenable: appState.fontScaleNotifier,
      builder: (context, fontScale, _) => MaterialApp(
        title: '原传',
        debugShowCheckedModeBanner: false,
        builder: (context, child) {
          // 应用内字号覆盖系统超大字号，保证布局稳定；设置页可随时调整。
          final media = MediaQuery.of(context);
          return MediaQuery(
            data: media.copyWith(
              textScaler: TextScaler.linear(fontScale),
            ),
            // 截图遮罩放在导航器（含所有弹窗）上面：有弹窗时截图，遮罩也在最前，
            // 弹窗被暂时藏起，截完原样回来。
            child: AnimatedBuilder(
              animation: appState,
              builder: (context, _) {
                final shooting =
                    appState.isDesktop && appState.screenshotImage != null;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    Offstage(
                      offstage: shooting,
                      child: TickerMode(enabled: !shooting, child: child!),
                    ),
                    if (shooting)
                      Overlay(initialEntries: [
                        OverlayEntry(
                            builder: (_) =>
                                ScreenshotOverlay(appState: appState)),
                      ]),
                  ],
                );
              },
            ),
          );
        },
        // 固定中文：系统是日文时，汉字不会被换成日文字形（“复”“处”等字缺笔画、粗细不一）。
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        navigatorKey: navigatorKey,
        theme: buildAppTheme(Brightness.light, fontFamily),
        darkTheme: buildAppTheme(Brightness.dark, fontFamily),
        themeMode: themeMode,
        home: AnimatedBuilder(
          animation: appState,
          builder: (context, _) {
            if (appState.startupError != null) {
              return Scaffold(
                body: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline,
                            size: 48, color: Colors.red),
                        const SizedBox(height: 16),
                        const Text('应用启动失败', style: TextStyle(fontSize: 22)),
                        const SizedBox(height: 12),
                        SelectableText(appState.startupError!),
                      ],
                    ),
                  ),
                ),
              );
            }
            if (!appState.initialized) {
              return const Scaffold(
                body: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LaunchMark(),
                      SizedBox(height: 24),
                      Text('正在启动局域网传输服务…'),
                    ],
                  ),
                ),
              );
            }
            final content = switch (appState.displayMode) {
              DisplayMode.bar =>
                Scaffold(body: FloatingBar(appState: appState)),
              DisplayMode.panel =>
                Scaffold(body: QuickPanel(appState: appState)),
              // 电脑端用全新的三栏界面；手机端保持原样。
              DisplayMode.full => appState.isDesktop
                  ? DesktopShell(appState: appState)
                  : MobileHome(appState: appState),
            };
            if (!appState.isDesktop) return content;
            // 截图时：遮罩盖在原界面上面，原界面不拆掉。以前是直接把整个界面
            // 换成遮罩，截完再重新建一遍——所以每次截图后都像“重新加载”了一次
            // （进场动画重播、列表滚动位置丢失）。
            // 截图遮罩已移到 MaterialApp.builder 里（盖在弹窗之上）。
            // 无边框窗口：Flutter 层透明手柄显式调用系统缩放（主窗口 4px，小窗 / 悬浮条 8px）。
            return DragToResizeArea(
                resizeEdgeSize:
                    appState.displayMode == DisplayMode.full ? 4 : 8,
                child: content);
          },
        ),
      ),
      ),
      ),
    );
  }
}
