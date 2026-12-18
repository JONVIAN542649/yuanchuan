import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Windows 系统托盘、截图快捷键、鼠标侧键截图。
///
/// 全部由原生主线程实现（windows/runner/flutter_window.cpp）。旧版在 Dart
/// isolate 里自建窗口收 Win32 消息，而 isolate 不固定在某个系统线程上，
/// 消息时收时丢——这就是托盘图标自己消失、快捷键时灵时不灵的根因。
class TrayService {
  TrayService._();

  static TrayService? _instance;
  static bool get supported => !kIsWeb && Platform.isWindows;
  static TrayService get instance => _instance ??= TrayService._();

  static const _channel = MethodChannel('yuanchuan/native');

  void Function(String event)? _onEvent;
  bool _started = false;

  Future<bool> start(void Function(String event) onEvent,
      {String tooltip = '原传', String? iconPath}) async {
    if (!supported) return false;
    _onEvent = onEvent;
    _channel.setMethodCallHandler((call) async {
      final argument = call.arguments;
      if (call.method == 'event' && argument is String) {
        _onEvent?.call(argument);
      }
      return null;
    });
    final ok = await _call<bool>(
        'trayShow', {'tip': tooltip, 'icon': iconPath ?? ''});
    _started = ok == true;
    return _started;
  }

  Future<T?> _call<T>(String method, [Object? arguments]) async {
    if (!supported) return null;
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } catch (error) {
      debugPrint('原生调用 $method 失败：$error');
      return null;
    }
  }

  void setTooltip(String text) =>
      unawaited(_call<void>('traySetTip', {'tip': text}));

  /// 根据任务栏深浅主题返回对应托盘图标文件名。
  static String selectTrayIconName({required bool taskbarLight}) =>
      taskbarLight ? 'tray_icon_light.ico' : 'tray_icon_dark.ico';

  /// 查询 Windows 任务栏是否为浅色主题（SystemUsesLightTheme）。
  Future<bool> isTaskbarLight() async =>
      await _call<bool>('isTaskbarLight') ?? false;

  /// 更换托盘图标（.ico 路径）。
  void setIcon(String path) =>
      unawaited(_call<void>('traySetIcon', {'icon': path}));

  void setUnread(bool hasUnread, {String tooltip = '原传'}) =>
      setTooltip(hasUnread ? '$tooltip · 有新文件' : tooltip);

  void showBalloon(String message, {String title = '原传'}) => unawaited(
      _call<void>('trayBalloon', {'title': title, 'message': message}));

  /// 注册全局截图快捷键；vk 为 0 表示取消。返回 false 表示被其他软件占用。
  Future<bool> setHotkey(int modifiers, int virtualKey) async =>
      await _call<bool>('setHotkey', {'mods': modifiers, 'vk': virtualKey}) ??
      false;

  /// 鼠标侧键截图：0 关闭，1 后退侧键，2 前进侧键。
  Future<bool> setMouseHotkey(int button) async =>
      await _call<bool>('setMouseHotkey', {'button': button}) ?? false;

  /// 把文件拖出窗口（到桌面、微信、资源管理器）。拖放结束后返回是否放下。
  Future<bool> dragFiles(List<String> paths) async =>
      await _call<bool>('dragFiles', paths) ?? false;

  /// 开始监听系统剪贴板变化（事件 "clipboard"）。
  void watchClipboard() => unawaited(_call<void>('watchClipboard'));

  /// 退出保底：原生端 4 秒后强制结束进程。
  void armExitFallback() => unawaited(_call<void>('armExit'));

  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    await _call<void>('trayHide')
        .timeout(const Duration(milliseconds: 500), onTimeout: () => null);
  }
}
