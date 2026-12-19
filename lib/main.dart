import 'dart:async';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
// 修复 CI 报错：PointerDeviceKind 显式从手势库导入，不依赖 material.dart 是否间接导出它。
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
// 桌面端给无边框的小窗补上 8px 透明缩放手柄。
// ignore: deprecated_member_use
import 'package:window_manager/legacy.dart' show DragToResizeArea;

import 'pages/desktop_shell.dart';
import 'pages/mobile_home.dart';
import 'pages/quick_panel.dart';
import 'pages/screenshot_overlay.dart';
import 'services/app_state.dart';
import 'reminders/store.dart';
import 'services/update_service.dart';
import 'services/window_presenter.dart';
import 'theme/app_theme.dart';

/// T49 修复：左侧栏等区域反馈"鼠标拖不动"——Flutter 默认的 dragDevices 不包含鼠标/触控板，
///   只认触屏，桌面端用鼠标按住拖拽想滚动列表时完全没反应（滚轮仍然能用，但拖拽滚不动）。
///   这里显式把鼠标、触控板、触屏、手写笔全部加进允许拖拽滚动的设备里。
/// （T51 的"滚动间隔改成 0.05s"实际对应 theme/smooth_scroll.dart 里 SmoothScrollController
/// 的滚轮动画时长，已经在那边直接改成 50ms，不在这里重复处理。）
class _QuickScrollBehavior extends MaterialScrollBehavior {
  const _QuickScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
        PointerDeviceKind.unknown,
      };
}

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  if (reminderStore case WindowsReminders windows) windows.start();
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
    startSilent: startSilent,
  ));
}

class YuanChuanApp extends StatefulWidget {
  const YuanChuanApp({
    this.startSilent = false,
    super.key,
  });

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
        scrollBehavior: const _QuickScrollBehavior(),
        builder: (context, child) {
          // 截图遮罩放在导航器（含所有弹窗）上面：有弹窗时截图，遮罩也在最前，
          // 弹窗被暂时藏起，截完原样回来。截图遮罩始终保持 1:1 物理像素。
          final media = MediaQuery.of(context);
          return AnimatedBuilder(
            animation: Listenable.merge([
              appState,
              appState.uiScaleNotifier,
              appState.autoZoomOnMaximizeNotifier,
              WindowPresenter.maximizedNotifier,
            ]),
            builder: (context, _) {
              final shooting =
                  appState.isDesktop && appState.screenshotImage != null;
              final zoom = appState.isDesktop
                  ? effectiveDesktopUiScale(
                      baseScale: appState.uiScale,
                      autoZoomOnMaximize: appState.autoZoomOnMaximize,
                      maximized: WindowPresenter.maximizedNotifier.value,
                      mode: appState.displayMode,
                      windowSize: media.size,
                    )
                  : 1.0;

              Widget appView;
              if ((zoom - 1.0).abs() < 0.001) {
                appView = MediaQuery(
                  data: media.copyWith(
                    // 修复：原来直接拿 fontScale 整个替换系统字号缩放，相当于手机系统里调的
                    // "超大字体"对原传完全无效。改成叠加：系统比例 × 应用自己的字号倍率，
                    // 再夹一个上下限防止两个缩放叠在一起把排版挤爆。
                    textScaler: TextScaler.linear(
                        (media.textScaler.scale(1) * fontScale).clamp(0.7, 2.2)),
                  ),
                  child: child!,
                );
              } else {
                appView = LayoutBuilder(
                  builder: (context, constraints) {
                    final logicalW = constraints.maxWidth / zoom;
                    final logicalH = constraints.maxHeight / zoom;
                    return MediaQuery(
                      data: media.copyWith(
                        size: Size(logicalW, logicalH),
                        devicePixelRatio: media.devicePixelRatio * zoom,
                        padding: media.padding / zoom,
                        viewPadding: media.viewPadding / zoom,
                        viewInsets: media.viewInsets / zoom,
                        textScaler: TextScaler.linear(
                            (media.textScaler.scale(1) * fontScale).clamp(0.7, 2.2)),
                      ),
                      child: FittedBox(
                        fit: BoxFit.fill,
                        alignment: Alignment.topLeft,
                        child: SizedBox(
                          width: logicalW,
                          height: logicalH,
                          child: child!,
                        ),
                      ),
                    );
                  },
                );
              }

              if (appState.isDesktop) {
                appView = CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.equal,
                        control: true): () => unawaited(appState.stepUiScale(0.05)),
                    const SingleActivator(LogicalKeyboardKey.numpadAdd,
                        control: true): () => unawaited(appState.stepUiScale(0.05)),
                    const SingleActivator(LogicalKeyboardKey.minus,
                        control: true): () => unawaited(appState.stepUiScale(-0.05)),
                    const SingleActivator(LogicalKeyboardKey.numpadSubtract,
                        control: true): () => unawaited(appState.stepUiScale(-0.05)),
                    const SingleActivator(LogicalKeyboardKey.digit0,
                        control: true): () => unawaited(
                        appState.setUiScale(AppState.defaultUiScale)),
                    const SingleActivator(LogicalKeyboardKey.numpad0,
                        control: true): () => unawaited(
                        appState.setUiScale(AppState.defaultUiScale)),
                  },
                  child: appView,
                );
              }

              return Stack(
                fit: StackFit.expand,
                children: [
                  Offstage(
                    offstage: shooting,
                    child: TickerMode(enabled: !shooting, child: appView),
                  ),
                  if (shooting)
                    MediaQuery(
                      data: media,
                      child: Overlay(initialEntries: [
                        OverlayEntry(
                            builder: (_) =>
                                ScreenshotOverlay(appState: appState)),
                      ]),
                    ),
                ],
              );
            },
          );
        },
        // 固定中文：系统是日文时，汉字不会被换成日文字形（“复”“处”等字缺笔画、粗细不一）。
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: const [
          // ignore: deprecated_member_use
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          // ignore: deprecated_member_use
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
            // 无边框窗口：Flutter 层透明手柄显式调用系统缩放（主窗口 4px，小窗 8px）。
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
