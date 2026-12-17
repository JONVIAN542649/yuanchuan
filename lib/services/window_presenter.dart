import 'dart:async';
import 'package:flutter/services.dart' show MethodChannel;
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:win32/win32.dart' as win32;
// 0.7.0 起旧 API 收进 legacy.dart；悬浮条/小窗仍基于这套经典接口，
// 升级到 nativeapi 之前整文件沿用 legacy（仅 deprecation 提示）。
// ignore_for_file: deprecated_member_use
import 'package:window_manager/legacy.dart';

import 'app_state.dart';

/// EnumWindows 回调要求顶层函数：先把目标 PID 存进全局，再枚举本进程可见窗口。
int _enumTargetPid = 0;
int _enumFoundHwnd = 0;

int _enumWindowsCallback(int hwnd, int lParam) {
  final owner = calloc<ffi.Uint32>();
  try {
    win32.GetWindowThreadProcessId(hwnd, owner);
    // 按类名找 Flutter 主窗口：托盘隐藏窗口也属于本进程，
    // 不按类名区分会认错窗口；也不要求可见，主窗藏在托盘时同样要能找到。
    if (owner.value == _enumTargetPid) {
      final name = calloc<ffi.Uint16>(64).cast<Utf16>();
      try {
        win32.GetClassName(hwnd, name, 64);
        if (name.toDartString() == 'FLUTTER_RUNNER_WIN32_WINDOW') {
          _enumFoundHwnd = hwnd;
          return 0;
        }
      } finally {
        calloc.free(name);
      }
    }
  } finally {
    calloc.free(owner);
  }
  return 1;
}

/// Windows 端窗口形态与剪贴板。
///
/// 单窗口三种形态：完整主窗口 / 夸克式小窗 / 置顶悬浮条。
/// 悬浮条拖动、位置记忆、红点复制所需的 Win32 细节都收在这里。
class WindowPresenter with WindowListener {
  WindowPresenter._();

  // 悬浮条贴近 Windows 搜索栏的轻量尺寸，可自由拉伸。
  static const _barSize = Size(236, 40);
  static const _barMinSize = Size(96, 32);
  static const _barMaxSize = Size(560, 180);
  static const _panelSize = Size(380, 520);
  static const _panelMinSize = Size(300, 360);
  static const _fullSize = Size(1080, 720);
  static const _fullMinSize = Size(420, 520);
  static const _barXKey = 'local_file_drop.window.bar.x';
  static const _barYKey = 'local_file_drop.window.bar.y';
  static const _barWKey = 'local_file_drop.window.bar.w';
  static const _barHKey = 'local_file_drop.window.bar.h';
  static const _panelWKey = 'local_file_drop.window.panel.w';
  static const _panelHKey = 'local_file_drop.window.panel.h';
  static const _panelXKey = 'local_file_drop.window.panel.x';
  static const _panelYKey = 'local_file_drop.window.panel.y';
  static const _pinnedKey = 'local_file_drop.window.pinned';

  static WindowPresenter? _instance;

  /// 用户手动选的深浅色（null = 跟随系统），标题栏颜色跟着变。
  static ui.Brightness? themeOverride;

  static void refreshCaption() => _applyLightCaption(_findFlutterWindow());
  static DisplayMode? _currentMode;
  static bool _pinned = false;
  static Timer? _positionSaveTimer;
  static Timer? _resizeSaveTimer;
  static int _cachedHwnd = 0;
  static VoidCallback? onCloseRequested;
  static final ValueNotifier<bool> maximizedNotifier = ValueNotifier<bool>(false);

  static bool get pinned => _pinned;

  static bool get supported =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  static Future<void> init() async {
    if (!supported || _instance != null) return;
    await windowManager.ensureInitialized();
    final preferences = await SharedPreferences.getInstance();
    // 置顶按钮已经去掉：旧版本存下来的“置顶”一律清掉。
    _pinned = false;
    await preferences.remove(_pinnedKey);
    _instance = WindowPresenter._();
    windowManager.addListener(_instance!);
    maximizedNotifier.value = await windowManager.isMaximized();
  }

  static Future<void> minimize() => windowManager.minimize();

  static Future<void> toggleMaximize() async {
    if (await windowManager.isMaximized()) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }
  }

  static Future<void> closeWindow() => windowManager.close();

  /// 切换主窗置顶；悬浮条和小窗本身就始终置顶，不受此开关影响。
  static Future<void> setPinned(bool value) async {
    _pinned = value;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(_pinnedKey, value);
    if (_currentMode == DisplayMode.full) {
      await windowManager.setAlwaysOnTop(value);
    }
  }

  /// 查找本进程可见顶层窗口句柄（Flutter 主窗口）。
  /// 切到托盘隐藏后窗口不可见，此时沿用上次句柄，避免位置/尺寸设置落空。
  static int _findFlutterWindow() {
    if (!Platform.isWindows) return 0;
    if (_cachedHwnd != 0 && win32.IsWindow(_cachedHwnd) != 0) {
      return _cachedHwnd;
    }
    _enumTargetPid = win32.GetCurrentProcessId();
    _enumFoundHwnd = 0;
    final pointer =
        ffi.Pointer.fromFunction<win32.WNDENUMPROC>(_enumWindowsCallback, 1);
    win32.EnumWindows(pointer, 0);
    if (_enumFoundHwnd != 0) _cachedHwnd = _enumFoundHwnd;
    return _enumFoundHwnd;
  }

  /// 把窗口坐标（物理像素）换算成 Flutter 逻辑坐标所需的缩放。
  static double _dpiScale(int hwnd) {
    final dpi = hwnd != 0 ? win32.GetDpiForWindow(hwnd) : 0;
    return dpi >= 96 ? dpi / 96.0 : 1.0;
  }

  /// 让系统标题栏走浅色（白色）配色：关闭沉浸深色、标题栏刷白、文字黑色、边框浅灰。
  /// Win10 1809+ 生效（35/36 仅 Win11，失败返回非 0 无副作用）。
  static void _applyLightCaption(int hwnd) {
    if (!Platform.isWindows || hwnd == 0) return;
    final value = calloc<ffi.Uint32>();
    try {
      const sizeOfDword = 4;
      // 跟随系统深浅色：标题栏与应用主题保持一致。
      final dark = themeOverride == null
          ? ui.PlatformDispatcher.instance.platformBrightness ==
              ui.Brightness.dark
          : themeOverride == ui.Brightness.dark;
      value.value = dark ? 1 : 0; // USE_IMMERSIVE_DARK_MODE
      win32.DwmSetWindowAttribute(hwnd, 20, value, sizeOfDword);
      value.value = dark ? 0x00242626 : 0x00EEF4F5; // 标题栏颜色（0x00BBGGRR），与界面底色一致
      win32.DwmSetWindowAttribute(hwnd, 35, value, sizeOfDword);
      value.value = dark ? 0x00F5F3F1 : 0x002A2215; // 标题文字
      win32.DwmSetWindowAttribute(hwnd, 36, value, sizeOfDword);
      value.value = dark ? 0x003A3D3D : 0x00D8E1E4; // 窗口边框
      win32.DwmSetWindowAttribute(hwnd, 34, value, sizeOfDword);
    } finally {
      calloc.free(value);
    }
  }

  /// 形态切换是工具操作，不需要 DWM 的缩放/淡入过渡，否则会有明显拖影延迟。
  static void _disableTransitions(int hwnd) {
    if (!Platform.isWindows || hwnd == 0) return;
    final value = calloc<ffi.Uint32>();
    try {
      value.value = 1;
      win32.DwmSetWindowAttribute(
        hwnd,
        win32.DWMWA_TRANSITIONS_FORCEDISABLED,
        value,
        4,
      );
    } finally {
      calloc.free(value);
    }
  }

  /// 读取窗口物理坐标并换算为 Flutter 逻辑坐标。
  static ({double x, double y, double width, double height})? _windowBoundsDip(
      int hwnd) {
    if (!Platform.isWindows || hwnd == 0) return null;
    final rect = calloc<win32.RECT>();
    try {
      if (win32.GetWindowRect(hwnd, rect) == 0) return null;
      final scale = _dpiScale(hwnd);
      return (
        x: rect.ref.left / scale,
        y: rect.ref.top / scale,
        width: (rect.ref.right - rect.ref.left) / scale,
        height: (rect.ref.bottom - rect.ref.top) / scale,
      );
    } finally {
      calloc.free(rect);
    }
  }

  /// 插件调用的尺寸接口是异步平台通道，连续切换时会出现肉眼可见的滞后。
  /// 这里在显示后用 Win32 再落一次最终边界，保证即时到位。
  static void _applyBoundsDirect(
    int hwnd,
    ({double x, double y, double width, double height}) bounds,
  ) {
    if (!Platform.isWindows || hwnd == 0) return;
    final scale = _dpiScale(hwnd);
    win32.SetWindowPos(
      hwnd,
      0,
      (bounds.x * scale).round(),
      (bounds.y * scale).round(),
      (bounds.width * scale).round(),
      (bounds.height * scale).round(),
      win32.SWP_NOZORDER | win32.SWP_NOACTIVATE | win32.SWP_SHOWWINDOW,
    );
  }

  static double _screenWidthDip(int hwnd) =>
      win32.GetSystemMetrics(win32.SM_CXSCREEN) / _dpiScale(hwnd);

  static double _screenHeightDip(int hwnd) =>
      win32.GetSystemMetrics(win32.SM_CYSCREEN) / _dpiScale(hwnd);

  /// 可用工作区（排除任务栏），避免窗口底部导航被任务栏盖住。
  static ({double x, double y, double width, double height})? _workAreaDip(
      int hwnd) {
    if (!Platform.isWindows) return null;
    final rect = calloc<win32.RECT>();
    try {
      if (win32.SystemParametersInfo(
            win32.SPI_GETWORKAREA,
            0,
            rect.cast(),
            0,
          ) ==
          0) {
        return null;
      }
      final scale = _dpiScale(hwnd);
      return (
        x: rect.ref.left / scale,
        y: rect.ref.top / scale,
        width: (rect.ref.right - rect.ref.left) / scale,
        height: (rect.ref.bottom - rect.ref.top) / scale,
      );
    } finally {
      calloc.free(rect);
    }
  }

  static double _clampAxis(double value, double min, double max) {
    if (max < min) return min;
    return value < min ? min : (value > max ? max : value);
  }

  /// 计算三种形态的目标边界；悬浮条和小窗都会记住上次的位置与尺寸。
  static Future<({double x, double y, double width, double height})>
      _targetBounds(
    DisplayMode mode,
    int hwnd, {
    required bool restorePosition,
  }) async {
    final preferences = await SharedPreferences.getInstance();
    final work = _workAreaDip(hwnd);
    final areaX = work?.x ?? 0;
    final areaY = work?.y ?? 0;
    final areaW = work?.width ?? _screenWidthDip(hwnd);
    final areaH = work?.height ?? _screenHeightDip(hwnd);
    if (mode == DisplayMode.bar) {
      final maxWidth =
          _barMaxSize.width < areaW - 16 ? _barMaxSize.width : areaW - 16;
      final maxHeight =
          _barMaxSize.height < areaH - 16 ? _barMaxSize.height : areaH - 16;
      final width = (preferences.getDouble(_barWKey) ?? _barSize.width)
          .clamp(_barMinSize.width, maxWidth)
          .toDouble();
      final height = (preferences.getDouble(_barHKey) ?? _barSize.height)
          .clamp(_barMinSize.height, maxHeight)
          .toDouble();
      final x = _clampAxis(
        preferences.getDouble(_barXKey) ?? (areaX + areaW - width - 24),
        areaX + 8,
        areaX + areaW - width - 8,
      );
      final y = _clampAxis(
        preferences.getDouble(_barYKey) ?? (areaY + areaH - height - 24),
        areaY + 8,
        areaY + areaH - height - 8,
      );
      return (x: x, y: y, width: width, height: height);
    }
    if (mode == DisplayMode.panel) {
      final width = (preferences.getDouble(_panelWKey) ?? _panelSize.width)
          .clamp(_panelMinSize.width, areaW - 32)
          .toDouble();
      final height = (preferences.getDouble(_panelHKey) ?? _panelSize.height)
          .clamp(_panelMinSize.height, areaH - 32)
          .toDouble();
      final x = _clampAxis(
        preferences.getDouble(_panelXKey) ?? (areaX + areaW - width - 24),
        areaX + 8,
        areaX + areaW - width - 8,
      );
      final y = _clampAxis(
        preferences.getDouble(_panelYKey) ?? (areaY + areaH - height - 24),
        areaY + 8,
        areaY + areaH - height - 8,
      );
      return (x: x, y: y, width: width, height: height);
    }
    final current = _windowBoundsDip(hwnd);
    final width = restorePosition
        ? (_fullSize.width < areaW - 32 ? _fullSize.width : areaW - 32)
        : (current?.width ?? _fullSize.width);
    final height = restorePosition
        ? (_fullSize.height < areaH - 32 ? _fullSize.height : areaH - 32)
        : (current?.height ?? _fullSize.height);
    return (
      x: restorePosition
          ? areaX + (areaW - width) / 2
          : (current?.x ?? areaX + 40),
      y: restorePosition
          ? areaY + (areaH - height) / 2
          : (current?.y ?? areaY + 40),
      width: width,
      height: height,
    );
  }

  static Future<void> applyMode(DisplayMode mode,
      {bool restorePosition = false}) async {
    if (!supported) return;
    final hwnd = _findFlutterWindow();
    // 同形态只恢复显示，不重复重建标题栏/尺寸，避免无意义的系统动画。
    if (_currentMode == mode) {
      await windowManager.show();
      if (mode != DisplayMode.bar) await windowManager.focus();
      _applyLightCaption(hwnd);
      _disableTransitions(hwnd);
      return;
    }
    _currentMode = mode;
    try {
      final target = await _targetBounds(
        mode,
        hwnd,
        restorePosition: restorePosition,
      );
      switch (mode) {
        case DisplayMode.bar:
          await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
          await windowManager.setAlwaysOnTop(true);
          await windowManager.setSkipTaskbar(true);
          await windowManager.setResizable(true);
          await windowManager.setMinimumSize(_barMinSize);
          await windowManager.setMaximumSize(_barMaxSize);
          break;
        case DisplayMode.panel:
          await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
          await windowManager.setAlwaysOnTop(true);
          await windowManager.setSkipTaskbar(false);
          await windowManager.setResizable(true);
          await windowManager.setMinimumSize(_panelMinSize);
          await windowManager.setMaximumSize(const Size(10000, 10000));
          break;
        case DisplayMode.full:
          // 隐藏系统标题栏，由界面自己画（和侧栏融为一体，不像网页窗口）。
          await windowManager.setTitleBarStyle(TitleBarStyle.hidden,
              windowButtonVisibility: false);
          // 主窗口不置顶；只有小窗和悬浮条置顶。
          await windowManager.setAlwaysOnTop(false);
          await windowManager.setSkipTaskbar(false);
          await windowManager.setResizable(true);
          await windowManager.setMinimumSize(_fullMinSize);
          await windowManager.setMaximumSize(const Size(10000, 10000));
          break;
      }
      await windowManager.setSize(Size(target.width, target.height));
      await windowManager.setPosition(Offset(target.x, target.y));
      await windowManager.show();
      if (mode != DisplayMode.bar) {
        await windowManager.focus();
      }
      // 启动阶段窗口可能尚未可见，前面找不到句柄；显示后重新取一次，
      // 确保尺寸、位置、白色标题栏真正落到主窗口上。
      final visibleHwnd = _findFlutterWindow();
      // 平台通道是异步的；再用原生一次落最终边界，形态切换即时到位。
      _applyBoundsDirect(visibleHwnd, target);
      // setTitleBarStyle/show 会重建或覆盖非客户区配色，必须在显示后再刷白。
      _applyLightCaption(visibleHwnd);
      _disableTransitions(visibleHwnd);
      // 插件在 Windows 上还有异步收尾，再补一次避免偶发被深色主题覆盖。
      Timer(const Duration(milliseconds: 120), () {
        if (_currentMode == mode) {
          final currentHwnd = _findFlutterWindow();
          _applyBoundsDirect(currentHwnd, target);
          _applyLightCaption(currentHwnd);
          _disableTransitions(currentHwnd);
        }
      });
    } catch (error) {
      // 窗口插件偶发失败不应拖垮传输服务；保持当前形态继续运行。
      debugPrint('窗口形态切换失败（$mode）：$error');
    }
  }

  /// 拦截窗口关闭按钮：点 X 时不退出，由上层决定隐藏到托盘。
  static Future<void> setPreventClose(bool prevent) =>
      windowManager.setPreventClose(prevent);

  /// 从托盘恢复：显示并置前。
  static Future<void> showAndFocus() async {
    await windowManager.show();
    final hwnd = _findFlutterWindow();
    if (hwnd != 0) {
      // 最小化或跑到屏幕外时也能找回来。
      if (win32.IsIconic(hwnd) != 0) win32.ShowWindow(hwnd, win32.SW_RESTORE);
      _ensureOnScreen(hwnd);
      win32.SetForegroundWindow(hwnd);
    }
    await windowManager.focus();
  }

  /// 窗口完全不在任何显示器上（拔了副屏、坐标记错）时移回主屏中央。
  static void _ensureOnScreen(int hwnd) {
    final rect = calloc<win32.RECT>();
    try {
      if (win32.GetWindowRect(hwnd, rect) == 0) return;
      final monitor = win32.MonitorFromRect(rect, 0); // MONITOR_DEFAULTTONULL
      if (monitor != 0) return;
      final w = rect.ref.right - rect.ref.left;
      final h = rect.ref.bottom - rect.ref.top;
      final sw = win32.GetSystemMetrics(win32.SM_CXSCREEN);
      final sh = win32.GetSystemMetrics(win32.SM_CYSCREEN);
      win32.SetWindowPos(hwnd, 0, (sw - w) ~/ 2, (sh - h) ~/ 2, 0, 0,
          win32.SWP_NOSIZE | win32.SWP_NOZORDER);
    } finally {
      calloc.free(rect);
    }
  }

  /// 真正退出：解除拦截后强制关闭窗口。
  static Future<void> forceClose() async {
    await windowManager.setPreventClose(false);
    await windowManager.destroy();
  }

  // ---- 截图全屏遮罩 ----
  //
  // 原则：截图前窗口什么样，截完就什么样（开着 / 最小化 / 最大化 / 藏在托盘）。
  // 用 Windows 的 WindowPlacement 原样记录、原样放回——以前用 GetWindowRect，
  // 最小化时它返回的是屏幕外一个很小的矩形，放回去窗口就变成一条窄条。
  static ffi.Pointer<win32.WINDOWPLACEMENT>? _placement;
  static int _overlayPrevStyle = 0;
  static int _overlayPrevExStyle = 0;
  static bool _overlayWasVisible = true;
  static bool _overlayWasForeground = false;
  static bool _overlayTopmost = false;

  /// 截图前在最前面的那个窗口（比如浏览器）。截完把它放回原传上面，
  /// 原传不会被“顶”到最前。
  static int _overlayPrevForeground = 0;

  /// 关掉 Windows 的窗口动画（放大 / 淡入），全屏切换时就不会闪一下。
  static void _noTransitions(int hwnd) {
    final value = calloc<ffi.Int32>()..value = 1;
    try {
      // 3 = DWMWA_TRANSITIONS_FORCEDISABLED
      win32.DwmSetWindowAttribute(hwnd, 3, value, ffi.sizeOf<ffi.Int32>());
    } catch (_) {
    } finally {
      calloc.free(value);
    }
  }

  /// 截图前：只记下窗口状态。窗口保持原样（会和微信一样出现在截图里），
  /// 不隐藏、不挪动。
  static Future<void> hideForCapture() async {
    if (!supported) return;
    final hwnd = _findFlutterWindow();
    if (hwnd == 0) return;
    _overlayWasVisible = win32.IsWindowVisible(hwnd) != 0;
    final foreground = win32.GetForegroundWindow();
    _overlayWasForeground = foreground == hwnd;
    _overlayPrevForeground = foreground == hwnd ? 0 : foreground;
    _overlayTopmost = _currentMode != DisplayMode.full;
    final placement = _placement ??= calloc<win32.WINDOWPLACEMENT>();
    placement.ref.length = ffi.sizeOf<win32.WINDOWPLACEMENT>();
    win32.GetWindowPlacement(hwnd, placement);
    _overlayPrevStyle = win32.GetWindowLongPtr(hwnd, win32.GWL_STYLE);
    _overlayPrevExStyle = win32.GetWindowLongPtr(hwnd, win32.GWL_EXSTYLE);
  }

  /// 立刻全透明（结束截图的第一步，同步执行）。
  static void concealOverlay() {
    final hwnd = _findFlutterWindow();
    if (hwnd == 0) return;
    win32.SetLayeredWindowAttributes(hwnd, 0, 0, win32.LWA_ALPHA);
  }

  static void revealOverlay() {
    final hwnd = _findFlutterWindow();
    if (hwnd == 0) return;
    win32.SetLayeredWindowAttributes(hwnd, 0, 255, win32.LWA_ALPHA);
  }

  /// 抓屏完成后：先变全透明，再铺满主屏当遮罩，画好一帧才显示。
  static const _native = MethodChannel('yuanchuan/native');

  /// 截图开始：先抓一张屏幕盖在最上面（定格幕布），后面的窗口切换全在它后面做。
  static Future<void> freezeScreen() async {
    if (!supported) return;
    try {
      await _native.invokeMethod('freezeCapture');
      await _native.invokeMethod('freezeShow');
    } catch (_) {}
  }

  /// 退出截图前：把截图那一刻的画面重新盖上。
  static Future<void> showFreeze() async {
    if (!supported) return;
    try {
      await _native.invokeMethod('freezeShow');
    } catch (_) {}
  }

  static Future<void> _unfreeze({bool release = false}) async {
    try {
      await _native.invokeMethod('freezeHide', {'release': release ? 1 : 0});
    } catch (_) {}
  }

  static Future<void> enterOverlay() async {
    if (!supported) return;
    final hwnd = _findFlutterWindow();
    if (hwnd == 0) return;
    _noTransitions(hwnd);
    win32.SetWindowLongPtr(hwnd, win32.GWL_EXSTYLE,
        _overlayPrevExStyle | win32.WS_EX_LAYERED);
    win32.SetLayeredWindowAttributes(hwnd, 0, 0, win32.LWA_ALPHA);
    if (win32.IsIconic(hwnd) != 0) {
      win32.ShowWindow(hwnd, win32.SW_SHOWNOACTIVATE);
    }
    win32.SetWindowLongPtr(hwnd, win32.GWL_STYLE,
        win32.WS_POPUP | win32.WS_VISIBLE);
    final width = win32.GetSystemMetrics(win32.SM_CXSCREEN);
    final height = win32.GetSystemMetrics(win32.SM_CYSCREEN);
    win32.SetWindowPos(hwnd, win32.HWND_TOPMOST, 0, 0, width, height,
        win32.SWP_SHOWWINDOW | win32.SWP_FRAMECHANGED);
    win32.SetForegroundWindow(hwnd);
    // 在幕布后面等 Flutter 按全屏画好，再显示、放到幕布上面，最后撤幕布：
    // 屏幕上始终是同一张静止画面，没有中间帧。
    await _settleFrames();
    revealOverlay();
    try {
      await _native.invokeMethod('raiseTop');
    } catch (_) {}
    await _unfreeze();
  }

  /// 窗口改了大小后，Flutter 要再画好几帧、并等系统把新尺寸的画面交上去，
  /// 才能显示：只等两帧时会先露出一帧旧尺寸 / 旧界面的画面，就是那一下“闪”。
  static Future<void> _settleFrames() async {
    for (var i = 0; i < 4; i++) {
      SchedulerBinding.instance.scheduleFrame();
      await SchedulerBinding.instance.endOfFrame;
    }
    await Future<void>.delayed(const Duration(milliseconds: 34));
  }

  /// 结束截图：在透明状态下把样式、大小、位置、最小化/最大化/隐藏
  /// 一样一样摆回截图前的样子，最后才恢复不透明——用户看不到中间过程。
  /// （以前用 SetWindowPlacement 一步还原，最小化的窗口会变成一个
  ///  铺满全屏的黑窗口弹出来。）
  static Future<void> exitOverlay() async {
    if (!supported) return;
    final hwnd = _findFlutterWindow();
    final placement = _placement;
    if (hwnd == 0 || placement == null || _overlayPrevStyle == 0) {
      await _unfreeze(release: true);
      return;
    }
    // 退出：先把截图那一刻的画面（定格幕布）重新盖上，窗口在它后面恢复原样。
    try {
      await _native.invokeMethod('freezeShow');
    } catch (_) {}
    win32.SetLayeredWindowAttributes(hwnd, 0, 0, win32.LWA_ALPHA);
    final normal = placement.ref.rcNormalPosition;
    final left = normal.left, top = normal.top;
    final width = normal.right - normal.left;
    final height = normal.bottom - normal.top;
    final cmd = placement.ref.showCmd;
    final wasMinimized = cmd == win32.SW_SHOWMINIMIZED ||
        cmd == win32.SW_MINIMIZE ||
        cmd == win32.SW_SHOWMINNOACTIVE;
    final wasMaximized = cmd == win32.SW_SHOWMAXIMIZED;
    // 1. 样式（可见性单独处理）
    win32.SetWindowLongPtr(hwnd, win32.GWL_STYLE,
        (_overlayPrevStyle & ~(win32.WS_VISIBLE | win32.WS_MINIMIZE | win32.WS_MAXIMIZE)) |
            win32.WS_VISIBLE);
    // 2. 原来的大小和位置；主窗口不置顶，只有小窗 / 悬浮条置顶。
    win32.SetWindowPos(
        hwnd,
        _overlayTopmost ? win32.HWND_TOPMOST : win32.HWND_NOTOPMOST,
        left,
        top,
        width,
        height,
        win32.SWP_NOACTIVATE | win32.SWP_FRAMECHANGED);
    // 截图前原传被别的窗口压着：放回那个窗口下面，不抢到最前。
    final prev = _overlayPrevForeground;
    if (!_overlayTopmost && prev != 0 && win32.IsWindow(prev) != 0) {
      win32.SetWindowPos(hwnd, prev, 0, 0, 0, 0,
          win32.SWP_NOMOVE | win32.SWP_NOSIZE | win32.SWP_NOACTIVATE);
    }
    // 3. 原来的显示状态
    if (!_overlayWasVisible) {
      win32.ShowWindow(hwnd, win32.SW_HIDE);
    } else if (wasMinimized) {
      win32.ShowWindow(hwnd, win32.SW_SHOWMINNOACTIVE);
    } else if (wasMaximized) {
      win32.ShowWindow(hwnd, win32.SW_MAXIMIZE);
    }
    // 4. 等原界面按原来的大小画好，再恢复不透明（否则先露出一帧全屏大小的旧画面）。
    if (_overlayWasVisible && !wasMinimized) await _settleFrames();
    win32.SetLayeredWindowAttributes(hwnd, 0, 255, win32.LWA_ALPHA);
    win32.SetWindowLongPtr(hwnd, win32.GWL_EXSTYLE, _overlayPrevExStyle);
    if (!_overlayWasVisible) {
      await windowManager.hide();
    } else if (_overlayWasForeground && !wasMinimized) {
      win32.SetForegroundWindow(hwnd);
    }
    if (!_overlayWasForeground && prev != 0 && win32.IsWindow(prev) != 0) {
      win32.SetForegroundWindow(prev);
    }
    _overlayPrevForeground = 0;
    _overlayPrevStyle = 0;
    // 一切摆好后再撤幕布。
    await Future<void>.delayed(const Duration(milliseconds: 16));
    await _unfreeze(release: true);
  }

  /// 隐藏到托盘（窗口仍在，服务继续运行）。
  static Future<void> hideToTray() => windowManager.hide();

  /// 拖动窗口：直接投递系统非客户区拖动消息，不再走一遍平台通道。
  static Future<void> startDragging() async {
    if (!Platform.isWindows) return windowManager.startDragging();
    final hwnd = _findFlutterWindow();
    if (hwnd == 0) return windowManager.startDragging();
    win32.ReleaseCapture();
    win32.PostMessage(
      hwnd,
      win32.WM_SYSCOMMAND,
      win32.SC_MOVE | win32.HTCAPTION,
      0,
    );
  }

  @override
  void onWindowMaximize() {
    maximizedNotifier.value = true;
  }

  @override
  void onWindowUnmaximize() {
    maximizedNotifier.value = false;
  }

  @override
  void onWindowClose() {
    // setPreventClose(true) 时点 X 会触发本回调但窗口不关闭，
    // 由上层决定隐藏到托盘（而非退出）。
    onCloseRequested?.call();
  }

  @override
  void onWindowMove() {
    final mode = _currentMode;
    if (mode != DisplayMode.bar && mode != DisplayMode.panel) return;
    // 拖动过程中事件极密，合并到 250ms 后统一落盘。
    _positionSaveTimer?.cancel();
    _positionSaveTimer = Timer(const Duration(milliseconds: 250), () async {
      final bounds = _windowBoundsDip(_findFlutterWindow());
      if (bounds == null) return;
      final preferences = await SharedPreferences.getInstance();
      if (mode == DisplayMode.bar) {
        await preferences.setDouble(_barXKey, bounds.x);
        await preferences.setDouble(_barYKey, bounds.y);
      } else {
        await preferences.setDouble(_panelXKey, bounds.x);
        await preferences.setDouble(_panelYKey, bounds.y);
      }
    });
  }

  @override
  void onWindowResize() {
    final mode = _currentMode;
    if (mode != DisplayMode.bar && mode != DisplayMode.panel) return;
    // 缩放事件合并落盘，避免拖拽时高频写磁盘。
    _resizeSaveTimer?.cancel();
    _resizeSaveTimer = Timer(const Duration(milliseconds: 250), () async {
      final bounds = _windowBoundsDip(_findFlutterWindow());
      if (bounds == null) return;
      final preferences = await SharedPreferences.getInstance();
      if (mode == DisplayMode.bar) {
        await preferences.setDouble(_barWKey, bounds.width);
        await preferences.setDouble(_barHKey, bounds.height);
      } else {
        await preferences.setDouble(_panelWKey, bounds.width);
        await preferences.setDouble(_panelHKey, bounds.height);
      }
    });
  }

  /// 把一组本地文件路径放入剪贴板（CF_HDROP），
  /// 在资源管理器 Ctrl+V 即可粘贴任意数量、任意类型的文件。
  static Future<void> copyFilesToClipboard(List<String> paths) async {
    if (!Platform.isWindows || paths.isEmpty) return;
    final hwnd = _findFlutterWindow();
    if (win32.OpenClipboard(hwnd) == 0) {
      throw StateError('剪贴板暂不可用，请稍后重试');
    }
    final codeUnits = <int>[];
    for (final path in paths) {
      codeUnits.addAll(path.codeUnits);
      codeUnits.add(0);
    }
    codeUnits.add(0);
    // DROPFILES 固定 20 字节（pFiles/pt/fNC/fWide），后接 UTF-16 路径与双终止符。
    const dropFilesBytes = 20;
    final totalBytes = dropFilesBytes + codeUnits.length * 2;
    var hGlobal = ffi.Pointer.fromAddress(0);
    try {
      win32.EmptyClipboard();
      hGlobal = win32.GlobalAlloc(win32.GMEM_MOVEABLE, totalBytes);
      if (hGlobal.address == 0) {
        throw StateError('分配剪贴板内存失败');
      }
      final locked = win32.GlobalLock(hGlobal);
      final header = ffi.Pointer<win32.DROPFILES>.fromAddress(locked.address);
      header.ref.pFiles = dropFilesBytes;
      header.ref.pt.x = 0;
      header.ref.pt.y = 0;
      header.ref.fNC = 0;
      header.ref.fWide = 1;
      final cursor =
          ffi.Pointer<ffi.Uint16>.fromAddress(locked.address + dropFilesBytes);
      for (var index = 0; index < codeUnits.length; index++) {
        cursor[index] = codeUnits[index];
      }
      win32.GlobalUnlock(hGlobal);
      final placed = win32.SetClipboardData(win32.CF_HDROP, hGlobal.address);
      if (placed == 0) {
        throw StateError('写入剪贴板失败');
      }
      hGlobal = ffi.Pointer.fromAddress(0); // 所有权已移交系统。
    } finally {
      win32.CloseClipboard();
      if (hGlobal.address != 0) {
        win32.GlobalFree(hGlobal);
      }
    }
  }

  /// 读剪贴板里的文件 / 图片，返回可发送的本地路径（没有返回空列表）。
  /// - 资源管理器复制的文件（CF_HDROP）：原样返回路径；
  /// - 截图 / 浏览器“复制图片”（CF_DIB）：转成 PNG 存到临时目录再返回。
  static Future<List<String>> readClipboardFiles() async {
    if (!Platform.isWindows) return const [];
    final hwnd = _findFlutterWindow();
    if (win32.OpenClipboard(hwnd) == 0) return const [];
    try {
      if (win32.IsClipboardFormatAvailable(win32.CF_HDROP) != 0) {
        final handle = win32.GetClipboardData(win32.CF_HDROP);
        if (handle == 0) return const [];
        final count = win32.DragQueryFile(handle, 0xFFFFFFFF, ffi.nullptr, 0);
        final paths = <String>[];
        for (var i = 0; i < count; i++) {
          final length = win32.DragQueryFile(handle, i, ffi.nullptr, 0);
          final buffer = calloc<ffi.Uint16>(length + 1).cast<Utf16>();
          try {
            win32.DragQueryFile(handle, i, buffer, length + 1);
            paths.add(buffer.toDartString());
          } finally {
            calloc.free(buffer);
          }
        }
        return paths;
      }
      if (win32.IsClipboardFormatAvailable(win32.CF_DIB) == 0) return const [];
      final handle = win32.GetClipboardData(win32.CF_DIB);
      if (handle == 0) return const [];
      final memory = ffi.Pointer<ffi.Void>.fromAddress(handle);
      final size = win32.GlobalSize(memory);
      final locked = win32.GlobalLock(memory);
      if (locked.address == 0 || size < 40) return const [];
      Uint8List dib;
      try {
        dib = Uint8List.fromList(locked.cast<ffi.Uint8>().asTypedList(size));
      } finally {
        win32.GlobalUnlock(memory);
      }
      final path = await _dibToPng(dib);
      return path == null ? const [] : [path];
    } finally {
      win32.CloseClipboard();
    }
  }

  /// CF_DIB（BITMAPINFOHEADER + 像素）→ PNG 文件。
  static Future<String?> _dibToPng(Uint8List dib) async {
    final header = ByteData.sublistView(dib);
    final headerSize = header.getUint32(0, Endian.little);
    final width = header.getInt32(4, Endian.little);
    final rawHeight = header.getInt32(8, Endian.little);
    final bits = header.getUint16(14, Endian.little);
    final compression = header.getUint32(16, Endian.little);
    if (width <= 0 || rawHeight == 0 || (bits != 32 && bits != 24)) return null;
    final height = rawHeight.abs();
    final topDown = rawHeight < 0;
    var offset = headerSize;
    if (compression == 3 && headerSize == 40) offset += 12; // BI_BITFIELDS 掩码
    final stride = ((width * bits + 31) ~/ 32) * 4;
    if (offset + stride * height > dib.length) return null;
    final rgba = Uint8List(width * height * 4);
    var anyAlpha = false;
    for (var y = 0; y < height; y++) {
      final row = topDown ? y : height - 1 - y;
      final src = offset + row * stride;
      for (var x = 0; x < width; x++) {
        final s = src + x * (bits ~/ 8);
        final d = (y * width + x) * 4;
        rgba[d] = dib[s + 2];
        rgba[d + 1] = dib[s + 1];
        rgba[d + 2] = dib[s];
        final a = bits == 32 ? dib[s + 3] : 255;
        rgba[d + 3] = a;
        if (a != 0) anyAlpha = true;
      }
    }
    // 很多程序写 32 位但 alpha 全 0：当作不透明。
    if (!anyAlpha) {
      for (var i = 3; i < rgba.length; i += 4) {
        rgba[i] = 255;
      }
    }
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
        rgba, width, height, ui.PixelFormat.rgba8888, completer.complete);
    final image = await completer.future;
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (png == null) return null;
    final dir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}YuanChuan${Platform.pathSeparator}paste');
    await dir.create(recursive: true);
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final file = File('${dir.path}${Platform.pathSeparator}图片_'
        '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}.png');
    await file.writeAsBytes(png.buffer.asUint8List(), flush: true);
    return file.path;
  }
}
