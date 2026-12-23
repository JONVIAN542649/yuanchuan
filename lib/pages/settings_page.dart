import 'dart:async';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

import '../services/hotkey.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/fonts.dart';
import '../theme/smooth_scroll.dart';

import '../services/app_state.dart';
import '../services/autostart_service.dart';
import '../services/sound_service.dart';
import '../services/update_service.dart';
import '../services/remote_desktop_service.dart';
import 'devices_page.dart' show openScanner, showPairingDialog;
import 'update_page.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({required this.appState, super.key});

  final AppState appState;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage>
    with WidgetsBindingObserver {
  late final TextEditingController nameController;
  late final TextEditingController repoController;
  bool? _autostartEnabled;
  StartupMode _startupMode = StartupMode.silent;
  bool _checkingUpdate = false;
  final _nicknameFocus = FocusNode();
  void _saveNickname() {
    if (nameController.text != widget.appState.identityService.identity.name) {
      unawaited(widget.appState.renameDevice(nameController.text));
    }
  }

  bool _bootAutostart = false;
  bool _hideRecents = false;
  final _scroll = SmoothScrollController();

  @override
  void initState() {
    super.initState();
    _nicknameFocus.addListener(() {
      if (!_nicknameFocus.hasFocus) _saveNickname();
    });
    nameController = TextEditingController(
        text: widget.appState.identityService.identity.name);
    repoController = TextEditingController();
    WidgetsBinding.instance.addObserver(this);
    _loadAutostart();
    _loadUpdateRepo();
    _loadMobileOptions();
  }

  Future<void> _loadMobileOptions() async {
    if (!widget.appState.gateway.isAndroid) return;
    final results = await Future.wait([
      widget.appState.gateway.isBootAutostartEnabled(),
      widget.appState.gateway.isHideFromRecents(),
    ]);
    if (mounted) {
      setState(() {
        _bootAutostart = results[0];
        _hideRecents = results[1];
      });
    }
  }

  Future<void> _toggleBootAutostart(bool value) async {
    try {
      await widget.appState.gateway.setBootAutostart(value);
      if (mounted) {
        setState(() => _bootAutostart = value);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(value ? '已开启开机后台启动，如系统拦截请在手机设置中允许原传自启动' : '已关闭开机后台启动'),
        ));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _loadUpdateRepo() async {
    final repo = await UpdateService.configuredRepo();
    if (mounted) repoController.text = repo ?? '';
  }

  Future<void> _checkUpdate() async {
    setState(() => _checkingUpdate = true);
    try {
      final release = await UpdateService.check(force: true);
      if (!mounted) return;
      if (release == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('当前已是最新版本（v$appVersion）')),
        );
      } else {
        await showMotionDialog<bool>(
          context: context,
          builder: (_) => UpdateDialog(
              release: release, beforeInstall: widget.appState.flushPending),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _loadAutostart() async {
    final results = await Future.wait([
      AutostartService.isEnabled(),
      AutostartService.currentMode(),
    ]);
    if (mounted) {
      setState(() {
        _autostartEnabled = results[0] as bool;
        _startupMode = results[1] as StartupMode;
      });
    }
  }

  Future<void> _changeStartupMode(StartupMode mode) async {
    final previous = _startupMode;
    setState(() => _startupMode = mode);
    try {
      await AutostartService.setMode(mode);
      // 已开启自启时，立即用新形态重写注册表命令。
      if (_autostartEnabled == true) {
        await AutostartService.setEnabled(true);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _startupMode = previous);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Future<void> _toggleAutostart(bool value) async {
    try {
      await AutostartService.setEnabled(value);
      if (mounted) {
        setState(() => _autostartEnabled = value);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(value ? '已开启开机自启动（${_startupMode.label}）' : '已关闭开机自启动'),
        ));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      setState(() {});
      _loadMobileOptions();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _nicknameFocus.dispose();
    nameController.dispose();
    repoController.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _pickAvatar() async {
    final error = await pickAndSetAvatar(widget.appState);
    if (!mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error)));
    }
    setState(() {});
  }

  Future<void> _recordHotkey() async {
    final result = await showMotionDialog<(int, int)>(
      context: context,
      builder: (_) => const _HotkeyRecorder(),
    );
    if (result == null || !mounted) return;
    final ok = await widget.appState.setScreenshotHotkey(result.$1, result.$2);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok
            ? '截图快捷键已改为 ${widget.appState.screenshotHotkeyLabel}'
            : '${hotkeyLabel(result.$1, result.$2)} 已被其他软件占用，换一个试试')));
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.appState;
    final android = state.gateway.isAndroid;
    final parts = <_Section>[
      // ── 本机资料 ──
      _Section(
        title: '本机资料',
        child: Row(
          children: [
            Tooltip(
              message: '更换头像（右键或长按清除）',
              child: GestureDetector(
                onTap: _pickAvatar,
                onSecondaryTap: () => unawaited(state.setSelfAvatar(null)),
                onLongPress: () => unawaited(state.setSelfAvatar(null)),
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: DeviceAvatar(
                    size: android ? 36 : 52,
                    icon: android ? Icons.smartphone : Icons.computer,
                    bytes: state.selfAvatarBytes,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: TextField(
                controller: nameController,
                focusNode: _nicknameFocus,
                onSubmitted: (_) => _nicknameFocus.unfocus(),
                decoration: InputDecoration(
                    hintText: state.defaultDeviceName,
                    isDense: true,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    filled: false,
                    contentPadding: EdgeInsets.zero),
              ),
            ),
            if (android)
              for (final scan in [true, false])
                Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 9),
                            minimumSize: const Size(0, 34),
                            shape: const StadiumBorder()),
                        onPressed: () => scan
                            ? openScanner(context, state)
                            : showPairingDialog(context, state),
                        child: Text(scan ? '扫码' : '配对码',
                            style: const TextStyle(fontSize: 12)))),
          ],
        ),
      ),
      // ── 配对设备 ──
      _Section(
        title: '配对设备',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!android)
              OutlinedButton.icon(
                  onPressed: () => showPairingDialog(context, state),
                  icon: const Icon(Icons.qr_code_2_rounded),
                  label: const Text('本机配对码')),
            if (state.deviceStore.devices.isEmpty)
              Text('暂无已配对设备', style: TextStyle(color: context.subtle))
            else
              for (final device in state.deviceStore.devices)
                _Row(
                  icon: Icons.verified_user_outlined,
                  title: device.name,
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: '删除配对',
                    onPressed: () async {
                      await state.removeDevice(device.id);
                      if (context.mounted) setState(() {});
                    },
                  ),
                ),
          ],
        ),
      ),
      // ── 外观（按字数短 → 长） ──
      _Section(
        title: '外观',
        child: ValueListenableBuilder<double>(
          valueListenable: state.fontScaleNotifier,
          builder: (context, scale, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ValueListenableBuilder<ThemeMode>(
                valueListenable: state.themeModeNotifier,
                builder: (context, mode, _) => _Row(
                  icon: Icons.contrast_outlined,
                  title: '主题',
                  trailing: SegmentedButton<ThemeMode>(
                    showSelectedIcon: false,
                    style:
                        const ButtonStyle(visualDensity: VisualDensity.compact),
                    segments: const [
                      ButtonSegment(value: ThemeMode.light, label: Text('浅色')),
                      ButtonSegment(value: ThemeMode.dark, label: Text('深色')),
                      ButtonSegment(
                          value: ThemeMode.system, label: Text('跟随系统')),
                    ],
                    selected: {mode},
                    onSelectionChanged: (value) =>
                        unawaited(state.setThemeMode(value.first)),
                  ),
                ),
              ),
              ValueListenableBuilder<String?>(
                valueListenable: state.fontFamilyNotifier,
                builder: (context, family, _) => _Row(
                  icon: Icons.font_download_outlined,
                  title: '字体',
                  trailing: Padding(
                      padding: EdgeInsets.only(right: android ? 48 : 0),
                      child: DropdownButton<String?>(
                        alignment: AlignmentDirectional.centerEnd,
                        selectedItemBuilder: (_) => [
                          for (final choice in fontChoices)
                            SizedBox(
                                width: 90,
                                child: Align(
                                    alignment: Alignment.centerRight,
                                    child: Text(
                                        choice.label
                                            .replaceAll('（默认）', '')
                                            .trim(),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontFamily: choice.family)))),
                        ],
                        value: fontChoices.any((c) => c.family == family)
                            ? family
                            : null,
                        underline: const SizedBox.shrink(),
                        borderRadius: BorderRadius.circular(14),
                        items: [
                          for (final choice in fontChoices)
                            DropdownMenuItem<String?>(
                              value: choice.family,
                              child: Text(choice.label,
                                  style: TextStyle(fontFamily: choice.family)),
                            ),
                        ],
                        onChanged: (value) =>
                            unawaited(state.setFontFamily(value)),
                      )),
                ),
              ),
              _Row(
                icon: Icons.format_size,
                title: '字号',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if ((scale - AppState.defaultFontScale).abs() > 0.001)
                      TextButton(
                        style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact),
                        onPressed: () => unawaited(
                            state.setFontScale(AppState.defaultFontScale)),
                        child:
                            const Text('恢复默认', style: TextStyle(fontSize: 12)),
                      ),
                    Text('${(scale * 100).round()}%',
                        style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: context.subtle)),
                  ],
                ),
              ),
              Slider(
                value: scale,
                min: 0.85,
                max: android ? 1.6 : 1.4,
                divisions: android ? 15 : 11,
                label: '${(scale * 100).round()}%',
                onChanged: (value) => unawaited(state.setFontScale(value)),
              ),
              if (!android)
                ValueListenableBuilder<double>(
                  valueListenable: state.uiScaleNotifier,
                  builder: (context, uiScale, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _Row(
                        icon: Icons.zoom_in_rounded,
                        title: '界面缩放',
                        help: '调整桌面端整体界面与弹窗缩放比例，支持 Ctrl + / - / 0 快捷缩放',
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if ((uiScale - AppState.defaultUiScale).abs() >
                                0.001)
                              TextButton(
                                style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact),
                                onPressed: () => unawaited(
                                    state.setUiScale(AppState.defaultUiScale)),
                                child: const Text('恢复默认',
                                    style: TextStyle(fontSize: 12)),
                              ),
                            IconButton(
                              icon: const Icon(Icons.remove_rounded, size: 18),
                              visualDensity: VisualDensity.compact,
                              tooltip: '缩小 (Ctrl + -)',
                              onPressed: uiScale <= 0.851
                                  ? null
                                  : () => unawaited(state.stepUiScale(-0.05)),
                            ),
                            Text('${(uiScale * 100).round()}%',
                                style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: context.subtle)),
                            IconButton(
                              icon: const Icon(Icons.add_rounded, size: 18),
                              visualDensity: VisualDensity.compact,
                              tooltip: '放大 (Ctrl + +)',
                              onPressed: uiScale >= 1.499
                                  ? null
                                  : () => unawaited(state.stepUiScale(0.05)),
                            ),
                          ],
                        ),
                      ),
                      Slider(
                        value: uiScale,
                        min: 0.85,
                        max: 1.5,
                        divisions: 13,
                        label: '${(uiScale * 100).round()}%',
                        onChanged: (value) =>
                            unawaited(state.setUiScale(value)),
                      ),
                    ],
                  ),
                ),
              if (!android)
                ValueListenableBuilder<bool>(
                  valueListenable: state.autoZoomOnMaximizeNotifier,
                  builder: (context, autoZoom, _) => _SwitchRow(
                    icon: Icons.open_in_full_rounded,
                    title: '最大化放大',
                    help: '窗口最大化时自动适度放大界面与弹窗，避免大屏下内容偏小',
                    value: autoZoom,
                    onChanged: (value) =>
                        unawaited(state.setAutoZoomOnMaximize(value)),
                  ),
                ),
            ],
          ),
        ),
      ),
      // ── 接收 ──
      _Section(
        title: '接收',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Row(
              icon: Icons.folder_outlined,
              title: '保存位置',
              help: '收到的文件存在这里；同名文件会自动加序号，不会覆盖',
              below: FutureBuilder(
                future: state.gateway.receiveDirectory(),
                builder: (context, snapshot) => SelectableText(
                  snapshot.hasError
                      ? '无法访问，请先授予文件访问权限'
                      : snapshot.data?.path ?? '…',
                  style: TextStyle(fontSize: 12.5, color: context.subtle),
                ),
              ),
            ),
            if (android)
              FutureBuilder<bool>(
                future: state.gateway.hasStorageAccess(),
                builder: (context, snapshot) {
                  if (snapshot.data != false) return const SizedBox.shrink();
                  return _Row(
                    icon: Icons.warning_amber_rounded,
                    title: '需要文件访问权限',
                    trailing: TextButton(
                      onPressed: () async {
                        await state.gateway.requestStorageAccess();
                        if (mounted) setState(() {});
                      },
                      child: const Text('去授权'),
                    ),
                  );
                },
              ),
            _SwitchRow(
              icon: Icons.mark_chat_read_outlined,
              title: '自动接收',
              help: '开启后自动接收已配对设备发来的文件；关闭则每次新会话弹窗确认（60 秒不处理自动拒绝）',
              value: !state.askBeforeReceive,
              onChanged: (value) => state.setAskBeforeReceive(!value),
            ),
            if (!android)
              _SwitchRow(
                  icon: Icons.content_paste_go_rounded,
                  title: "自动复制",
                  value: state.autoCopyReceived,
                  onChanged: state.setAutoCopyReceived),
          ],
        ),
      ),
      // ── 提示音 ──
      _Section(
        title: '提示音',
        help: '6 款柔音可选，点击喇叭即可试听。Android 8+ 自动按音效切换独立通知渠道。',
        child: Column(
          children: [
            _Row(
              icon: Icons.chat_bubble_outline_rounded,
              title: '消息音效',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButton<String>(
                    value: normalizeSoundId(state.messageSound),
                    underline: const SizedBox.shrink(),
                    borderRadius: BorderRadius.circular(14),
                    isDense: true,
                    items: [
                      for (final s in notificationSounds)
                        DropdownMenuItem(value: s.id, child: Text(s.label)),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        unawaited(state.setMessageSound(value));
                        setState(() {});
                      }
                    },
                  ),
                  IconButton(
                    tooltip: '试听',
                    icon: const Icon(Icons.volume_up_outlined, size: 19),
                    onPressed: state.messageSound == 'mute'
                        ? null
                        : () =>
                            unawaited(SoundService.play(state.messageSound)),
                  ),
                ],
              ),
            ),
            _Row(
              icon: Icons.notifications_none_rounded,
              title: '待办音效',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButton<String>(
                    value: normalizeSoundId(state.todoSound),
                    underline: const SizedBox.shrink(),
                    borderRadius: BorderRadius.circular(14),
                    isDense: true,
                    items: [
                      for (final s in notificationSounds)
                        DropdownMenuItem(value: s.id, child: Text(s.label)),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        unawaited(state.setTodoSound(value));
                        setState(() {});
                      }
                    },
                  ),
                  IconButton(
                    tooltip: '试听',
                    icon: const Icon(Icons.volume_up_outlined, size: 19),
                    onPressed: state.todoSound == 'mute'
                        ? null
                        : () => unawaited(SoundService.play(state.todoSound)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      // ── 截图（电脑） ──
      if (!android)
        _Section(
          title: '截图',
          child: Column(
            children: [
              _Row(
                icon: Icons.keyboard_outlined,
                title: '截图热键',
                help: '框选好后再按一次截图键 = 复制，Enter = 发给手机，Esc = 退出',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                        state.screenshotHotkeyUnavailable
                            ? '${state.screenshotHotkeyLabel} 被占用'
                            : state.screenshotHotkeyLabel,
                        style: TextStyle(
                            fontSize: 13,
                            color: state.screenshotHotkeyUnavailable
                                ? Colors.orange
                                : context.subtle)),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: _recordHotkey,
                      child: const Text('修改'),
                    ),
                  ],
                ),
              ),
              _Row(
                icon: Icons.mouse_outlined,
                title: '侧键截图',
                help: '选中的侧键会变成截图键，它原来的前进/后退功能会失效',
                trailing: DropdownButton<int>(
                  value: state.mouseHotkey,
                  underline: const SizedBox.shrink(),
                  borderRadius: BorderRadius.circular(14),
                  items: const [
                    DropdownMenuItem(value: 0, child: Text('不使用')),
                    DropdownMenuItem(value: 1, child: Text('后退侧键')),
                    DropdownMenuItem(value: 2, child: Text('前进侧键')),
                  ],
                  onChanged: (value) async {
                    await state.setMouseHotkey(value ?? 0);
                    if (mounted) setState(() {});
                  },
                ),
              ),
            ],
          ),
        ),
      if (state.hasAutoSync)
        // ── 自动同步（手机） ──
        _Section(
          title: '自动同步',
          child: Column(
            children: [
              if (state.deviceStore.devices.length >= 2)
                _Row(
                  icon: Icons.computer_outlined,
                  title: '同步目标',
                  help: state.autoSync.pausedCount > 0
                      ? '旧队列有 ${state.autoSync.pausedCount} 项无法确认目标，已暂停。请手动选择文件发送。'
                      : '系统截屏、悬浮球截屏和录屏必须指定设备，离线时等待该设备上线',
                  trailing: DropdownButton<String>(
                    value: () {
                      final preferred = state.autoSync.preferredTargetId;
                      final ids = {
                        for (final device in state.deviceStore.devices)
                          device.id,
                      };
                      return preferred != null && ids.contains(preferred)
                          ? preferred
                          : '';
                    }(),
                    underline: const SizedBox.shrink(),
                    borderRadius: BorderRadius.circular(14),
                    items: [
                      const DropdownMenuItem(value: '', child: Text('自动')),
                      for (final device in state.deviceStore.devices)
                        DropdownMenuItem(
                            value: device.id,
                            child: Text(device.name,
                                overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (value) async {
                      await state.setSyncTargetDevice(
                          (value == null || value.isEmpty) ? null : value);
                      if (context.mounted) setState(() {});
                    },
                  ),
                ),
              _SwitchRow(
                icon: Icons.content_paste_rounded,
                title: '剪切互通',
                help: '在配对设备间同步剪贴板文字',
                value: android
                    ? state.autoSync.clipboardEnabled
                    : state.autoSync.desktopClipboardOptIn,
                onChanged: (value) async {
                  await state.setSyncClipboard(value);
                  if (context.mounted) setState(() {});
                },
              ),
              if (android)
                _SwitchRow(
                  icon: Icons.download_rounded,
                  title: '同步文件',
                  help:
                      '连接期间，下载目录及其子文件夹（微信、QQ、浏览器等）新下载的文件自动发到电脑；安装包和下载中的临时文件除外',
                  value: state.autoSync.filesEnabled,
                  onChanged: (value) async {
                    await state.setSyncFiles(value);
                    if (context.mounted) setState(() {});
                  },
                ),
            ],
          ),
        ),
      // ── 悬浮与后台（手机，按字数短 → 长） ──
      if (android)
        _Section(
          title: '悬浮与后台',
          child: Column(
            children: [
              _SwitchRow(
                icon: Icons.power_settings_new_rounded,
                title: '开机自启',
                value: _bootAutostart,
                onChanged: _toggleBootAutostart,
              ),
              _SwitchRow(
                icon: Icons.folder_shared_outlined,
                title: '免确认共享',
                help: '允许已配对电脑直接查看手机最近一小时的文件，无需每次弹窗确认',
                value: state.recentAlwaysAllowEnabled,
                onChanged: (value) =>
                    unawaited(state.setRecentAlwaysAllowEnabled(value)),
              ),
              _SwitchRow(
                icon: Icons.visibility_off_outlined,
                title: '隐藏任务卡',
                help: '开启后多任务界面里看不到原传，后台照常接收文件。从桌面图标、通知或悬浮球都能打开',
                value: _hideRecents,
                onChanged: (value) async {
                  await widget.appState.gateway.setHideFromRecents(value);
                  if (mounted) setState(() => _hideRecents = value);
                },
              ),
              _SwitchRow(
                icon: Icons.content_paste_search_outlined,
                title: '远程剪贴板',
                help: '允许已配对电脑 Any 在局域网直连下读取/写入手机剪贴板，可随时关闭',
                value: state.phoneRpc.permissions.clipboardRead &&
                    state.phoneRpc.permissions.clipboardWrite,
                onChanged: (value) async {
                  await state.phoneRpc.update(state.phoneRpc.permissions
                      .copyWith(clipboardRead: value, clipboardWrite: value));
                  if (mounted) setState(() {});
                },
              ),
              _SwitchRow(
                icon: Icons.folder_open_outlined,
                title: '远程读文件',
                help: '允许已配对电脑 Any 读取原传共享目录内的文件，可随时关闭',
                value: state.phoneRpc.permissions.fileRead,
                onChanged: (value) async {
                  await state.phoneRpc.update(
                      state.phoneRpc.permissions.copyWith(fileRead: value));
                  if (mounted) setState(() {});
                },
              ),
            ],
          ),
        ),
      // ── 窗口与启动（电脑） ──
      if (!android)
        _Section(
          title: '窗口与启动',
          child: Column(
            children: [
              if (_autostartEnabled == true)
                _Row(
                  icon: Icons.launch_outlined,
                  title: '启动状态',
                  help: '静默驻托盘：不弹窗口，点托盘图标唤出。',
                  trailing: DropdownButton<StartupMode>(
                    value: _startupMode,
                    underline: const SizedBox.shrink(),
                    borderRadius: BorderRadius.circular(14),
                    items: [
                      for (final mode in StartupMode.values)
                        DropdownMenuItem(value: mode, child: Text(mode.label)),
                    ],
                    onChanged: (mode) {
                      if (mode != null) unawaited(_changeStartupMode(mode));
                    },
                  ),
                ),
              _Row(
                icon: Icons.picture_in_picture_alt_outlined,
                title: '窗口形态',
                trailing: OutlinedButton(
                  onPressed: () => state.setDisplayMode(DisplayMode.panel),
                  child: const Text('悬浮小窗'),
                ),
              ),
              _SwitchRow(
                icon: Icons.power_settings_new_rounded,
                title: '开机自启',
                value: _autostartEnabled ?? false,
                onChanged: _autostartEnabled == null ? null : _toggleAutostart,
              ),
            ],
          ),
        ),
      // ── 关于原传 ──
      _Section(
        title: '关于原传',
        help: '文件只在已配对设备间加密直连，不经过第三方服务器；原样传输不压缩，完成后做 SHA-256 校验。',
        child: _Row(
          icon: Icons.info_outline_rounded,
          title: '原传 v$appVersion',
          trailing: FilledButton.tonalIcon(
            onPressed: _checkingUpdate ? null : _checkUpdate,
            icon: _checkingUpdate
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.update, size: 18),
            label: Text(_checkingUpdate ? '正在检查…' : '检查更新'),
          ),
        ),
      ),
    ];
    final byTitle = {for (final part in parts) part.title: part.child};
    _Section group(String title, List<String> keys) => _Section(
        title: title,
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final key in keys)
            if (byTitle[key] != null) byTitle[key]!
        ]));
    final sections = android
        ? [
            group('账号与设备', ['本机资料', '配对设备']),
            group('外观与声音', ['外观', '提示音']),
            group('传输与同步', ['接收', '自动同步']),
            group('后台与关于', ['悬浮与后台', '关于原传']),
          ]
        : parts;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 780),
        child: ListView.separated(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
          itemCount: sections.length,
          separatorBuilder: (_, __) => const SizedBox(height: 12),
          itemBuilder: (context, index) => sections[index],
        ),
      ),
    );
  }
}

/// 点左下角头像弹出的“个人资料”窗口：换头像、改昵称。
Future<void> showProfileDialog(BuildContext context, AppState appState) =>
    showMotionDialog<void>(
      context: context,
      builder: (_) => _ProfileDialog(appState: appState),
    );

class _ProfileDialog extends StatefulWidget {
  const _ProfileDialog({required this.appState});

  final AppState appState;

  @override
  State<_ProfileDialog> createState() => _ProfileDialogState();
}

class _ProfileDialogState extends State<_ProfileDialog> {
  late final _name = TextEditingController(
      text: widget.appState.identityService.identity.name);
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final error = await pickAndSetAvatar(widget.appState);
    if (!mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error)));
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.appState;
    final android = state.gateway.isAndroid;
    return AlertDialog(
      title: const Text('个人资料'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Tooltip(
              message: '点击更换头像',
              child: GestureDetector(
                onTap: _pick,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Stack(
                    alignment: Alignment.bottomRight,
                    children: [
                      DeviceAvatar(
                        size: 88,
                        icon: android ? Icons.smartphone : Icons.computer,
                        bytes: state.selfAvatarBytes,
                      ),
                      Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: context.accentFill,
                          shape: BoxShape.circle,
                          border: Border.all(color: context.surface, width: 2),
                        ),
                        child: Icon(Icons.photo_camera_outlined,
                            size: 15, color: context.onAccent),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                TextButton(onPressed: _pick, child: const Text('更换头像')),
                if (state.selfAvatarBytes != null)
                  TextButton(
                    onPressed: () async {
                      await state.setSelfAvatar(null);
                      if (mounted) setState(() {});
                    },
                    child: const Text('恢复默认'),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _name,
              autofocus: true,
              decoration: InputDecoration(
                labelText: '昵称',
                hintText: state.defaultDeviceName,
                helperText: '对方看到的名字。留空时显示机型',
              ),
              onSubmitted: (_) => _save(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: const Text('保存'),
        ),
      ],
    );
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    await widget.appState.renameDevice(_name.text);
    if (!mounted) return;
    Navigator.pop(context);
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已保存')));
  }
}

/// 选一张图，裁成正方形缩到 96×96 PNG 保存为本机头像。失败返回原因。
Future<String?> pickAndSetAvatar(AppState appState) async {
  try {
    final picked = await FilePicker.platform
        .pickFiles(type: FileType.image, withData: true);
    final file = picked?.files.single;
    if (file == null) return null;
    final bytes = file.bytes ??
        (file.path == null ? null : await File(file.path!).readAsBytes());
    if (bytes == null) return null;
    final codec = await ui.instantiateImageCodec(bytes);
    final source = (await codec.getNextFrame()).image;
    final side = source.width < source.height ? source.width : source.height;
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      source,
      ui.Rect.fromLTWH((source.width - side) / 2, (source.height - side) / 2,
          side.toDouble(), side.toDouble()),
      const ui.Rect.fromLTWH(0, 0, 96, 96),
      ui.Paint()..filterQuality = ui.FilterQuality.high,
    );
    final small = await recorder.endRecording().toImage(96, 96);
    final png = await small.toByteData(format: ui.ImageByteFormat.png);
    source.dispose();
    small.dispose();
    if (png == null) return '头像设置失败';
    await appState.setSelfAvatar(base64Encode(png.buffer.asUint8List()));
    return null;
  } catch (error) {
    return '头像设置失败：$error';
  }
}

/// 电脑端“远程桌面”页的内容（左侧栏单独一页，不在设置里）。
class RemoteDesktopPanel extends StatefulWidget {
  const RemoteDesktopPanel({required this.appState, super.key});

  final AppState appState;

  @override
  State<RemoteDesktopPanel> createState() => RemoteDesktopPanelState();
}

class RemoteDesktopPanelState extends State<RemoteDesktopPanel> {
  static const _native = MethodChannel('yuanchuan/native');
  String? _selection;
  bool? _elevated;
  bool _restarting = false;
  bool _cursorRestoreFailed = false;

  @override
  void initState() {
    super.initState();
    unawaited(RemoteDesktopService.instance.loadPrefs());
    if (Platform.isWindows) _checkPrivileges();
  }

  Future<void> _checkPrivileges() async {
    try {
      final elevated = await _native.invokeMethod<bool>('isElevated');
      if (mounted) setState(() => _elevated = elevated);
    } on PlatformException {
      // Remote control remains available with the current privileges.
    }
  }

  Future<void> _restartElevated() async {
    final app = widget.appState;
    final messenger = ScaffoldMessenger.of(context);
    if (app.transferManager.activeTransferring > 0) {
      messenger.showSnackBar(const SnackBar(content: Text('请等文件传输完成后再重启')));
      return;
    }
    setState(() => _restarting = true);
    try {
      final code = await _native.invokeMethod<int>('runElevated', {
        'file': Platform.resolvedExecutable,
        'params': '--wait-pid=$pid',
        'visible': 1,
      });
      if (code == 0) {
        await app.exitApp();
      } else if (code != 1223 && mounted) {
        messenger.showSnackBar(
            const SnackBar(content: Text('管理员重启失败，请退出原传后右键选择以管理员身份运行')));
      }
    } on PlatformException catch (error) {
      if (mounted) {
        messenger
            .showSnackBar(SnackBar(content: Text(error.message ?? '重启失败')));
      }
    } finally {
      if (mounted) setState(() => _restarting = false);
    }
  }

  /// 用户点击「恢复系统光标」才会执行：成功才清除旧版标记，失败保留可重试。
  Future<void> _restoreLegacyCursor() async {
    final host = RemoteDesktopService.instance;
    final messenger = ScaffoldMessenger.of(context);
    final restored = host.restoreLegacySystemCursors();
    if (!mounted) return;
    setState(() => _cursorRestoreFailed = !restored);
    messenger.showSnackBar(SnackBar(
      content: Text(restored ? '已按 Windows 当前设置恢复系统光标' : '恢复未成功，旧版标记已保留，可稍后重试'),
    ));
  }

  /// 没有可信旧版标记时，原传不能猜测或自动重置，只提供 Windows 手动恢复说明。
  void _showCursorRecoveryHelp() {
    showMotionDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('手动恢复 Windows 光标'),
        content: const SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                  '如果没有旧版本远控留下的标记，原传不能确认光标异常是它造成的，不会自动改动或重置系统指针。请在 Windows 里手动恢复：'),
              SizedBox(height: 12),
              Text(
                  '1. 打开 设置 → 辅助功能 → 鼠标指针和触控：把“指针大小”滑杆改到相邻值，再拖回你原来的大小，Windows 会按当前设置重新加载指针。'),
              SizedBox(height: 8),
              Text('2. 或打开 控制面板 → 鼠标 → 指针：在“方案”里选回原来的方案（或点“使用默认值”），再点“应用”。'),
              SizedBox(height: 12),
              Text('指针大小、颜色和方案都是 Windows 自己的设置，原传不会保存或修改它们。'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final host = RemoteDesktopService.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([host, widget.appState]),
      builder: (context, _) {
        final devices = widget.appState.devices;
        final current = RemoteDesktopService.resolveDefaultDevice(
          devices: [
            for (final d in devices) (id: d.device.id, online: d.online),
          ],
          runningDeviceId: host.allowedDevice,
          manualSelection: _selection,
          lastDeviceId: host.lastDeviceId,
        );
        return _Section(
          title: '远程桌面',
          help:
              '将手机和电脑连接到同一 Wi-Fi 或热点。开启后，在手机与这台电脑的聊天页点右上角电脑图标。退出原传或关闭远控即结束授权。',
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (host.legacyCursorMarker) ...[
                  Container(
                    key: const ValueKey('legacy-cursor-banner'),
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: context.chip,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: context.line),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '检测到旧版本远控留下的系统光标替换标记',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: context.ink,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '旧版本可能把 Windows 系统指针换成了固定的 96×96 图案。点「恢复系统光标」会让 Windows 按当前设置重新加载全部系统指针，只执行一次，成功后清除该标记；不会改动你的指针大小、颜色或方案。',
                          style: TextStyle(fontSize: 12, color: context.subtle),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton(
                          key: const ValueKey('legacy-cursor-restore'),
                          onPressed: _restoreLegacyCursor,
                          child: const Text('恢复系统光标'),
                        ),
                        if (_cursorRestoreFailed) ...[
                          const SizedBox(height: 6),
                          Text(
                            '恢复未成功，旧版标记已保留，可稍后重试。',
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                const Text('允许控制这台电脑的设备'),
                DropdownButton<String>(
                  isExpanded: true,
                  value: current,
                  hint: Text(devices.isEmpty ? '请先与手机配对' : '选择已配对的手机'),
                  items: [
                    for (final d in devices)
                      DropdownMenuItem(
                        value: d.device.id,
                        child: Text(
                          '${d.device.name}${d.online ? "" : "（离线）"}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: host.running || host.busy
                      ? null
                      : (id) {
                          setState(() => _selection = id);
                          if (id != null) unawaited(host.setLastDevice(id));
                        },
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    const SizedBox(width: 64, child: Text('帧率')),
                    SegmentedButton<int>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: 60, label: Text('60')),
                        ButtonSegment(value: 90, label: Text('90')),
                        ButtonSegment(value: 120, label: Text('120')),
                      ],
                      selected: {host.targetFps},
                      onSelectionChanged: (s) =>
                          unawaited(host.setTargetFps(s.first)),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    const SizedBox(width: 64, child: Text('分辨率')),
                    SegmentedButton<int>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: 720, label: Text('720P')),
                        ButtonSegment(value: 1080, label: Text('1080P')),
                      ],
                      selected: {host.targetHeight},
                      onSelectionChanged: (s) =>
                          unawaited(host.setTargetHeight(s.first)),
                    ),
                  ],
                ),
                if (host.running) ...[
                  const SizedBox(height: 8),
                  Text(
                    '修改帧率或分辨率后，手机重新连接远控生效。',
                    style: TextStyle(fontSize: 12, color: context.subtle),
                  ),
                ],
                const SizedBox(height: 12),
                Text(
                  '指针大小与颜色可在手机远控的鼠标设置中调整。',
                  style: TextStyle(fontSize: 12.5, color: context.subtle),
                ),
                const SizedBox(height: 6),
                const Text(
                  '默认相对触控板，手指落下时保持光标位置。请保持电脑唤醒、显示器开启。',
                ),
                TextButton(
                  key: const ValueKey('cursor-manual-help'),
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: _showCursorRecoveryHelp,
                  child: const Text('本机光标异常放大？查看手动恢复方法'),
                ),
                const SizedBox(height: 8),
                if (_elevated == true)
                  const Text('原传正以管理员身份运行，可控制同一桌面的管理员窗口。')
                else if (_elevated == false) ...[
                  const Text('控制任务管理器等管理员窗口时，请在电脑上确认重启，再开启远控。管理员权限持续到退出原传。'),
                  TextButton.icon(
                    icon: const Icon(Icons.admin_panel_settings_outlined),
                    label: const Text('以管理员身份重启原传'),
                    onPressed: host.busy || host.running || _restarting
                        ? null
                        : _restartElevated,
                  ),
                  if (host.running) const Text('请先关闭远程桌面再重启。'),
                ],
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: host.busy || _restarting
                      ? null
                      : host.running
                          ? host.stop
                          : current == null
                              ? null
                              : () => host.start(current),
                  icon: Icon(host.running ? Icons.stop_outlined : Icons.desktop_windows),
                  label: Text(
                    host.busy
                        ? '启动中…'
                        : host.running
                            ? '关闭远程桌面'
                            : '开启远程桌面',
                  ),
                ),
                if (host.error != null)
                  Text(
                    host.error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 设置里的一行：图标 · 标题（可带 ? 说明） · 右侧控件；可选下方内容。
class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.title,
    this.help,
    this.trailing,
    this.below,
  });

  final IconData icon;
  final String title;
  final String? help;
  final Widget? trailing;
  final Widget? below;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(builder: (context, box) {
            final maxControl = (box.maxWidth - 112).clamp(80.0, 380.0);
            return ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(children: [
                  Icon(icon, size: 20, color: context.subtle),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Text(title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                              color: context.ink))),
                  if (trailing != null) ...[
                    const SizedBox(width: 8),
                    ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: maxControl),
                        child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: trailing!)),
                  ],
                ]));
          }),
          if (help != null)
            Padding(
                padding: const EdgeInsets.only(left: 32),
                child: Text(help!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: context.subtle))),
          if (below != null)
            Padding(
              padding: const EdgeInsets.only(left: 32, top: 4),
              child: below!,
            ),
        ],
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.icon,
    required this.title,
    required this.value,
    required this.onChanged,
    this.help,
  });

  final IconData icon;
  final String title;
  final String? help;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => _Row(
        icon: icon,
        title: title,
        help: help,
        // 去掉 Switch 自带的外边距，和下拉框、按钮右边缘对齐。
        trailing: Transform.scale(
            scale: 0.82,
            child: Switch(
              value: value,
              onChanged: onChanged,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            )),
      );
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.help});

  final String title;
  final Widget child;
  final String? help;

  @override
  Widget build(BuildContext context) {
    final empty = child is SizedBox && (child as SizedBox).height == 0;
    return Entrance(
      child: Container(
        padding: EdgeInsets.fromLTRB(20, 16, 20, empty ? 12 : 18),
        decoration: BoxDecoration(
          color: context.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: context.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(title,
                    style: TextStyle(
                        fontFamily: context.titleFont,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: context.ink)),
                if (help != null)
                  Expanded(
                      child: Text(help!,
                          maxLines: 1, overflow: TextOverflow.ellipsis)),
              ],
            ),
            if (!empty) ...[const SizedBox(height: 10), child],
          ],
        ),
      ),
    );
  }
}

/// 圈里一个问号：容易疑惑的设置把解释收起来，悬停或点击才显示。
class HelpTip extends StatelessWidget {
  const HelpTip(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: message,
      // 长说明自动换行，并和窗口左右留出边距，不会被裁掉。
      constraints: const BoxConstraints(maxWidth: 340),
      margin: const EdgeInsets.symmetric(horizontal: 24),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      textStyle: DefaultTextStyle.of(context).style.copyWith(
          fontSize: 12.5,
          height: 1.45,
          color: Colors.white,
          fontWeight: FontWeight.w400),
      triggerMode: TooltipTriggerMode.tap,
      waitDuration: const Duration(milliseconds: 200),
      showDuration: const Duration(seconds: 6),
      preferBelow: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Icon(Icons.help_outline_rounded,
            size: 16, color: context.subtle.withValues(alpha: 0.8)),
      ),
    );
  }
}

/// 按下想要的组合键即录入；Esc 取消。
class _HotkeyRecorder extends StatefulWidget {
  const _HotkeyRecorder();

  @override
  State<_HotkeyRecorder> createState() => _HotkeyRecorderState();
}

class _HotkeyRecorderState extends State<_HotkeyRecorder> {
  final _focus = FocusNode();
  String _preview = '请按下新的快捷键…';
  String? _error;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  int _mods() {
    final keyboard = HardwareKeyboard.instance;
    return (keyboard.isControlPressed ? modControl : 0) |
        (keyboard.isAltPressed ? modAlt : 0) |
        (keyboard.isShiftPressed ? modShift : 0) |
        (keyboard.isMetaPressed ? modWin : 0);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.pop(context);
      return KeyEventResult.handled;
    }
    final mods = _mods();
    final vk = windowsVirtualKey(event.logicalKey);
    if (vk == null) {
      setState(() => _preview = mods == 0
          ? '请按下新的快捷键…'
          : '${hotkeyLabel(mods, 0x41).replaceAll('+A', '')} + …');
      return KeyEventResult.handled;
    }
    if (mods == 0 && !isStandaloneKey(vk)) {
      setState(() => _error = '需要配合 Ctrl / Alt / Shift 使用（F1–F12、PrtSc 可单独用）');
      return KeyEventResult.handled;
    }
    Navigator.pop(context, (mods, vk));
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('设置截图快捷键'),
      content: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 18),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: context.chip,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(_preview,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w600)),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!,
                  style: const TextStyle(fontSize: 12.5, color: Colors.red)),
            ],
            const SizedBox(height: 8),
            const Text('Esc 取消',
                style: TextStyle(fontSize: 12, color: Color(0xFF71767B))),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, (0, 0)),
          child: const Text('不使用键盘快捷键'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ],
    );
  }
}
