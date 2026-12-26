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
import '../widgets/clean_controls.dart';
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
  int _pcCategory = 0;
  final _scroll = SmoothScrollController();
  Future<String?>? _receivePathFuture;
  Future<bool>? _storageAccessFuture;

  Future<String?> _cachedReceivePath(AppState state) {
    return _receivePathFuture ??= state.gateway
        .receiveDirectory()
        .then<String?>((dir) => dir.path)
        .catchError((Object _) => null);
  }

  Future<bool> _cachedStorageAccess(AppState state) {
    return _storageAccessFuture ??= state.gateway
        .hasStorageAccess()
        .catchError((Object _) => true);
  }

  bool get _androidPlatform =>
      widget.appState.gateway.isAndroid || isCleanAndroidPlatform();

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
    if (!_androidPlatform) return;
    try {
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
    } catch (_) {
      // 旧版 Android 或测试环境缺少通道时保持默认值。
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
    final android = _androidPlatform;
    return LayoutBuilder(builder: (context, constraints) {
      if (android) {
        final cards = _androidCards(state);
        return ListView.separated(
          key: const ValueKey('settings-android-list'),
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
          itemCount: cards.length,
          separatorBuilder: (_, __) => const SizedBox(height: 10),
          itemBuilder: (_, index) => Entrance(child: cards[index]),
        );
      }
      if (constraints.maxWidth >= 680) {
        final groups = _pcCategoryGroups(state, _pcCategory);
        return Center(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 812),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 152,
                    child: ListView(
                      padding: const EdgeInsets.only(bottom: 24),
                      children: [
                        for (var i = 0; i < _pcCategories.length; i++)
                          _SettingsNavItem(
                            key: ValueKey('settings-nav-$i'),
                            icon: _pcCategories[i].icon,
                            label: _pcCategories[i].title,
                            selected: i == _pcCategory,
                            onTap: () {
                              if (i == _pcCategory) return;
                              setState(() => _pcCategory = i);
                              if (_scroll.hasClients) _scroll.jumpTo(0);
                            },
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 20),
                  Expanded(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 640),
                        child: ListView.separated(
                          key: ValueKey('settings-pc-panel-$_pcCategory'),
                          controller: _scroll,
                          padding: const EdgeInsets.only(bottom: 28),
                          itemCount: groups.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 10),
                          itemBuilder: (_, index) =>
                              Entrance(child: groups[index]),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }
      // 窄窗：无侧栏，单列紧凑分组。
      final children = <Widget>[];
      for (var i = 0; i < _pcCategories.length; i++) {
        if (i > 0) children.add(const SizedBox(height: 14));
        children.add(Padding(
          padding: EdgeInsets.fromLTRB(2, i == 0 ? 0 : 4, 0, 6),
          child: Text(
            _pcCategories[i].title,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: context.subtle,
            ),
          ),
        ));
        final groups = _pcCategoryGroups(state, i);
        for (var j = 0; j < groups.length; j++) {
          if (j > 0) children.add(const SizedBox(height: 10));
          children.add(Entrance(child: groups[j]));
        }
      }
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: children,
          ),
        ),
      );
    });
  }

  Widget _compactIconButton({
    required IconData icon,
    required String tooltip,
    VoidCallback? onPressed,
    double size = 18,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: size),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
      style: IconButton.styleFrom(
        foregroundColor: context.subtle,
        disabledForegroundColor: context.subtle.withValues(alpha: 0.35),
        minimumSize: const Size(30, 30),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }

  Widget _profileRow(AppState state, {required bool android}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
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
                  size: android ? 36 : 42,
                  icon: android ? Icons.smartphone : Icons.computer,
                  bytes: state.selfAvatarBytes,
                ),
              ),
            ),
          ),
          SizedBox(width: android ? 10 : 12),
          Expanded(
            child: TextField(
              controller: nameController,
              focusNode: _nicknameFocus,
              onSubmitted: (_) => _nicknameFocus.unfocus(),
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w500,
                color: context.ink,
              ),
              decoration: InputDecoration(
                hintText: state.defaultDeviceName,
                hintStyle: TextStyle(color: context.subtle),
                isDense: true,
                isCollapsed: true,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                contentPadding: EdgeInsets.zero,
              ),
            ),
          ),
          if (android) ...[
            const SizedBox(width: 6),
            OutlinedButton(
              style: _compactOutlinedStyle(context).copyWith(
                padding: const WidgetStatePropertyAll(
                    EdgeInsets.symmetric(horizontal: 8)),
                minimumSize: const WidgetStatePropertyAll(Size(0, 30)),
              ),
              onPressed: () => openScanner(context, state),
              child: const Text('扫码'),
            ),
            const SizedBox(width: 4),
            OutlinedButton(
              style: _compactOutlinedStyle(context).copyWith(
                padding: const WidgetStatePropertyAll(
                    EdgeInsets.symmetric(horizontal: 8)),
                minimumSize: const WidgetStatePropertyAll(Size(0, 30)),
              ),
              onPressed: () => showPairingDialog(context, state),
              child: const Text('配对码'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _pairingCodeRow(AppState state) {
    return _SettingRow(
      icon: Icons.qr_code_2_rounded,
      title: '本机配对码',
      trailing: OutlinedButton(
        style: _compactOutlinedStyle(context),
        onPressed: () => showPairingDialog(context, state),
        child: const Text('出示'),
      ),
    );
  }

  List<Widget> _deviceRows(AppState state) {
    if (state.deviceStore.devices.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
          child: Text(
            '暂无已配对设备',
            style: TextStyle(fontSize: 12.5, color: context.subtle),
          ),
        ),
      ];
    }
    return [
      for (final device in state.deviceStore.devices)
        _SettingRow(
          icon: Icons.verified_user_outlined,
          title: device.name,
          trailing: _compactIconButton(
            icon: Icons.delete_outline,
            tooltip: '删除配对',
            onPressed: () async {
              await state.removeDevice(device.id);
              if (mounted) setState(() {});
            },
          ),
        ),
    ];
  }

  Widget _themeRow(AppState state) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: state.themeModeNotifier,
      builder: (context, mode, _) => _SettingRow(
        icon: Icons.contrast_outlined,
        title: '主题',
        trailing: CleanSlidingPill<ThemeMode>(
          key: const ValueKey('theme-pill'),
          options: const [
            CleanOption(ThemeMode.light, '浅色'),
            CleanOption(ThemeMode.dark, '深色'),
            CleanOption(ThemeMode.system, '跟随'),
          ],
          value: mode,
          itemWidth: 52,
          height: 30,
          onChanged: (value) => unawaited(state.setThemeMode(value)),
        ),
      ),
    );
  }

  String _shortFontLabel(String label) =>
      label.replaceAll('（默认）', '').replaceAll('（需已安装）', '').trim();

  Widget _fontRow(AppState state) {
    return ValueListenableBuilder<String?>(
      valueListenable: state.fontFamilyNotifier,
      builder: (context, family, _) => _SettingRow(
        icon: Icons.font_download_outlined,
        title: '字体',
        trailing: CleanSelectTrigger<String?>(
          key: const ValueKey('font-select'),
          value: family,
          maxWidth: 190,
          menuTitle: '选择字体',
          options: [
            for (final choice in fontChoices)
              CleanOption<String?>(
                choice.family,
                choice.label,
                shortLabel: _shortFontLabel(choice.label),
                style: TextStyle(fontFamily: choice.family),
              ),
          ],
          onChanged: (value) => unawaited(state.setFontFamily(value)),
        ),
      ),
    );
  }

  Widget _fontSizeRow(AppState state, {required bool android}) {
    return ValueListenableBuilder<double>(
      valueListenable: state.fontScaleNotifier,
      builder: (context, scale, _) => _SettingRow(
        icon: Icons.format_size,
        title: '字号',
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if ((scale - AppState.defaultFontScale).abs() > 0.001)
              TextButton(
                style: _compactTextStyle(context),
                onPressed: () =>
                    unawaited(state.setFontScale(AppState.defaultFontScale)),
                child: const Text('恢复默认'),
              ),
            Text(
              '${(scale * 100).round()}%',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: context.subtle,
              ),
            ),
          ],
        ),
        below: _CompactSlider(
          value: scale,
          min: 0.85,
          max: android ? 1.6 : 1.4,
          divisions: android ? 15 : 11,
          label: '${(scale * 100).round()}%',
          onChanged: (value) => unawaited(state.setFontScale(value)),
        ),
      ),
    );
  }

  Widget _uiScaleRow(AppState state) {
    return ValueListenableBuilder<double>(
      valueListenable: state.uiScaleNotifier,
      builder: (context, uiScale, _) => _SettingRow(
        icon: Icons.zoom_in_rounded,
        title: '界面缩放',
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if ((uiScale - AppState.defaultUiScale).abs() > 0.001)
              TextButton(
                style: _compactTextStyle(context),
                onPressed: () =>
                    unawaited(state.setUiScale(AppState.defaultUiScale)),
                child: const Text('恢复默认'),
              ),
            _compactIconButton(
              icon: Icons.remove_rounded,
              tooltip: '缩小 (Ctrl + -)',
              onPressed: uiScale <= 0.851
                  ? null
                  : () => unawaited(state.stepUiScale(-0.05)),
            ),
            Text(
              '${(uiScale * 100).round()}%',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: context.subtle,
              ),
            ),
            _compactIconButton(
              icon: Icons.add_rounded,
              tooltip: '放大 (Ctrl + +)',
              onPressed: uiScale >= 1.499
                  ? null
                  : () => unawaited(state.stepUiScale(0.05)),
            ),
          ],
        ),
        below: _CompactSlider(
          value: uiScale,
          min: 0.85,
          max: 1.5,
          divisions: 13,
          label: '${(uiScale * 100).round()}%',
          onChanged: (value) => unawaited(state.setUiScale(value)),
        ),
      ),
    );
  }

  Widget _autoZoomRow(AppState state) {
    return ValueListenableBuilder<bool>(
      valueListenable: state.autoZoomOnMaximizeNotifier,
      builder: (context, autoZoom, _) => _SettingRow(
        icon: Icons.open_in_full_rounded,
        title: '最大化放大',
        hint: '最大化时自动放大界面',
        trailing: _CleanSwitch(
          value: autoZoom,
          onChanged: (value) => unawaited(state.setAutoZoomOnMaximize(value)),
        ),
      ),
    );
  }

  Widget _soundRow(AppState state, {required bool todo}) {
    final soundId =
        normalizeSoundId(todo ? state.todoSound : state.messageSound);
    return _SettingRow(
      icon: todo
          ? Icons.notifications_none_rounded
          : Icons.chat_bubble_outline_rounded,
      title: todo ? '待办音效' : '消息音效',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CleanSelectTrigger<String>(
            key: ValueKey(todo ? 'todo-sound-select' : 'message-sound-select'),
            value: soundId,
            maxWidth: 130,
            menuTitle: todo ? '选择待办音效' : '选择消息音效',
            options: [
              for (final sound in notificationSounds)
                CleanOption<String>(sound.id, sound.label),
            ],
            onChanged: (value) {
              if (todo) {
                unawaited(state.setTodoSound(value));
              } else {
                unawaited(state.setMessageSound(value));
              }
              setState(() {});
            },
          ),
          const SizedBox(width: 2),
          _compactIconButton(
            icon: Icons.volume_up_outlined,
            tooltip: '试听',
            size: 19,
            onPressed: soundId == 'mute'
                ? null
                : () => unawaited(SoundService.play(
                    todo ? state.todoSound : state.messageSound)),
          ),
        ],
      ),
    );
  }

  Widget _saveLocationBlock(AppState state, {required bool android}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingRow(
          icon: Icons.folder_outlined,
          title: '保存位置',
          below: FutureBuilder<String?>(
            future: _cachedReceivePath(state),
            builder: (context, snapshot) => SelectableText(
              snapshot.connectionState != ConnectionState.done
                  ? '…'
                  : (snapshot.data ?? '无法访问，请先授予文件访问权限'),
              maxLines: 1,
              style: TextStyle(fontSize: 11.5, color: context.subtle),
            ),
          ),
        ),
        if (android)
          FutureBuilder<bool>(
            future: _cachedStorageAccess(state),
            builder: (context, snapshot) {
              if (snapshot.data != false) return const SizedBox.shrink();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Divider(height: 1, thickness: 1, color: context.line),
                  _SettingRow(
                    icon: Icons.warning_amber_rounded,
                    title: '文件权限',
                    trailing: TextButton(
                      style:
                          _compactTextStyle(context, foreground: context.ink),
                      onPressed: () async {
                        await state.gateway.requestStorageAccess();
                        if (mounted) {
                          setState(() {
                            _storageAccessFuture = null;
                            _receivePathFuture = null;
                          });
                        }
                      },
                      child: const Text('去授权'),
                    ),
                  ),
                ],
              );
            },
          ),
      ],
    );
  }

  Widget _autoReceiveRow(AppState state) {
    return _SettingRow(
      icon: Icons.mark_chat_read_outlined,
      title: '自动接收',
      hint: '关闭后接收前需确认',
      trailing: _CleanSwitch(
        value: !state.askBeforeReceive,
        onChanged: (value) async {
          await state.setAskBeforeReceive(!value);
          if (mounted) setState(() {});
        },
      ),
    );
  }

  Widget _autoCopyRow(AppState state) {
    return _SettingRow(
      icon: Icons.content_paste_go_rounded,
      title: '自动复制',
      trailing: _CleanSwitch(
        value: state.autoCopyReceived,
        onChanged: (value) async {
          await state.setAutoCopyReceived(value);
          if (mounted) setState(() {});
        },
      ),
    );
  }

  Widget _syncTargetRow(AppState state) {
    final preferred = state.autoSync.preferredTargetId;
    final ids = {
      for (final device in state.deviceStore.devices) device.id,
    };
    final current =
        preferred != null && ids.contains(preferred) ? preferred : '';
    return _SettingRow(
      icon: Icons.computer_outlined,
      title: '同步目标',
      hint: state.autoSync.pausedCount > 0 ? '旧队列已暂停，请手动发送' : null,
      trailing: CleanSelectTrigger<String>(
        key: const ValueKey('sync-target-select'),
        value: current,
        maxWidth: 150,
        menuTitle: '选择同步目标',
        options: [
          const CleanOption<String>('', '自动'),
          for (final device in state.deviceStore.devices)
            CleanOption<String>(device.id, device.name),
        ],
        onChanged: (value) async {
          await state.setSyncTargetDevice(value.isEmpty ? null : value);
          if (mounted) setState(() {});
        },
      ),
    );
  }

  Widget _clipboardSyncRow(AppState state, {required bool android}) {
    return _SettingRow(
      icon: Icons.content_paste_rounded,
      title: '剪切互通',
      trailing: _CleanSwitch(
        value: android
            ? state.autoSync.clipboardEnabled
            : state.autoSync.desktopClipboardOptIn,
        onChanged: (value) async {
          await state.setSyncClipboard(value);
          if (mounted) setState(() {});
        },
      ),
    );
  }

  Widget _syncFilesRow(AppState state) {
    return _SettingRow(
      icon: Icons.download_rounded,
      title: '同步文件',
      hint: '下载目录新文件自动发送',
      trailing: _CleanSwitch(
        value: state.autoSync.filesEnabled,
        onChanged: (value) async {
          await state.setSyncFiles(value);
          if (mounted) setState(() {});
        },
      ),
    );
  }

  Widget _screenshotRow(AppState state) {
    return _SettingRow(
      icon: Icons.keyboard_outlined,
      title: '截图热键',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            state.screenshotHotkeyUnavailable
                ? '${state.screenshotHotkeyLabel} 被占用'
                : state.screenshotHotkeyLabel,
            style: TextStyle(
              fontSize: 12,
              color: state.screenshotHotkeyUnavailable
                  ? context.danger
                  : context.subtle,
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            style: _compactOutlinedStyle(context),
            onPressed: _recordHotkey,
            child: const Text('修改'),
          ),
        ],
      ),
    );
  }

  List<Widget> _startupRows(AppState state) {
    return [
      _SettingRow(
        icon: Icons.power_settings_new_rounded,
        title: '开机自启',
        trailing: _CleanSwitch(
          value: _autostartEnabled ?? false,
          onChanged: _autostartEnabled == null ? null : _toggleAutostart,
        ),
      ),
      if (_autostartEnabled == true)
        _SettingRow(
          icon: Icons.launch_outlined,
          title: '启动状态',
          trailing: CleanSlidingPill<StartupMode>(
            key: const ValueKey('startup-pill'),
            options: [
              for (final mode in StartupMode.values)
                CleanOption<StartupMode>(mode, mode.label),
            ],
            value: _startupMode,
            itemWidth: 80,
            height: 30,
            onChanged: (mode) => unawaited(_changeStartupMode(mode)),
          ),
        ),
      _SettingRow(
        icon: Icons.picture_in_picture_alt_outlined,
        title: '窗口形态',
        trailing: OutlinedButton(
          style: _compactOutlinedStyle(context),
          onPressed: () => state.setDisplayMode(DisplayMode.panel),
          child: const Text('悬浮小窗'),
        ),
      ),
    ];
  }

  Widget _aboutRow(AppState state) {
    return _SettingRow(
      icon: Icons.info_outline_rounded,
      title: '原传 v$appVersion',
      trailing: OutlinedButton.icon(
        style: _compactOutlinedStyle(context),
        onPressed: _checkingUpdate ? null : _checkUpdate,
        icon: _checkingUpdate
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.update, size: 16),
        label: Text(_checkingUpdate ? '正在检查…' : '检查更新'),
      ),
    );
  }

  List<Widget> _appearanceRows(AppState state, {required bool android}) {
    return [
      _themeRow(state),
      _fontRow(state),
      _fontSizeRow(state, android: android),
      if (!android) _uiScaleRow(state),
      if (!android) _autoZoomRow(state),
    ];
  }

  List<Widget> _soundRows(AppState state) {
    return [
      _soundRow(state, todo: false),
      _soundRow(state, todo: true),
    ];
  }

  List<Widget> _receiveRows(AppState state, {required bool android}) {
    return [
      _saveLocationBlock(state, android: android),
      _autoReceiveRow(state),
      if (!android) _autoCopyRow(state),
    ];
  }

  List<Widget> _autoSyncRows(AppState state, {required bool android}) {
    return [
      if (state.deviceStore.devices.length >= 2) _syncTargetRow(state),
      _clipboardSyncRow(state, android: android),
      if (android) _syncFilesRow(state),
    ];
  }

  List<Widget> _backgroundRows(AppState state) {
    return [
      _SettingRow(
        icon: Icons.power_settings_new_rounded,
        title: '开机自启',
        trailing: _CleanSwitch(
          value: _bootAutostart,
          onChanged: _toggleBootAutostart,
        ),
      ),
      _SettingRow(
        icon: Icons.folder_shared_outlined,
        title: '免确认共享',
        hint: '最近文件免确认查看',
        trailing: _CleanSwitch(
          value: state.recentAlwaysAllowEnabled,
          onChanged: (value) async {
            await state.setRecentAlwaysAllowEnabled(value);
            if (mounted) setState(() {});
          },
        ),
      ),
      _SettingRow(
        icon: Icons.visibility_off_outlined,
        title: '隐藏任务卡',
        hint: '多任务界面隐藏',
        trailing: _CleanSwitch(
          value: _hideRecents,
          onChanged: (value) async {
            await state.gateway.setHideFromRecents(value);
            if (mounted) setState(() => _hideRecents = value);
          },
        ),
      ),
      _SettingRow(
        icon: Icons.content_paste_search_outlined,
        title: '远程剪贴板',
        trailing: _CleanSwitch(
          value: state.phoneRpc.permissions.clipboardRead &&
              state.phoneRpc.permissions.clipboardWrite,
          onChanged: (value) async {
            await state.phoneRpc.update(state.phoneRpc.permissions
                .copyWith(clipboardRead: value, clipboardWrite: value));
            if (mounted) setState(() {});
          },
        ),
      ),
      _SettingRow(
        icon: Icons.folder_open_outlined,
        title: '远程读文件',
        trailing: _CleanSwitch(
          value: state.phoneRpc.permissions.fileRead,
          onChanged: (value) async {
            await state.phoneRpc
                .update(state.phoneRpc.permissions.copyWith(fileRead: value));
            if (mounted) setState(() {});
          },
        ),
      ),
    ];
  }

  List<Widget> _pcCategoryGroups(AppState state, int index) {
    switch (index) {
      case 0:
        return [
          _SettingsGroupCard(
            title: '本机资料',
            children: [_profileRow(state, android: false)],
          ),
          _SettingsGroupCard(
            title: '配对设备',
            children: [
              _pairingCodeRow(state),
              ..._deviceRows(state),
            ],
          ),
        ];
      case 1:
        return [
          _SettingsGroupCard(
            title: '外观',
            children: _appearanceRows(state, android: false),
          ),
          _SettingsGroupCard(
            title: '提示音',
            children: _soundRows(state),
          ),
        ];
      case 2:
        return [
          _SettingsGroupCard(
            title: '接收',
            children: _receiveRows(state, android: false),
          ),
          if (state.hasAutoSync)
            _SettingsGroupCard(
              title: '自动同步',
              children: _autoSyncRows(state, android: false),
            ),
        ];
      case 3:
        return [
          _SettingsGroupCard(
            title: '窗口启动',
            children: _startupRows(state),
          ),
          _SettingsGroupCard(
            title: '截图',
            children: [_screenshotRow(state)],
          ),
        ];
      default:
        return [
          _SettingsGroupCard(
            title: '关于原传',
            children: [_aboutRow(state)],
          ),
        ];
    }
  }

  List<Widget> _androidCards(AppState state) {
    return [
      _SettingsGroupCard(
        key: const ValueKey('settings-android-group-0'),
        title: '账号与设备',
        children: [
          _profileRow(state, android: true),
          ..._deviceRows(state),
        ],
      ),
      _SettingsGroupCard(
        key: const ValueKey('settings-android-group-1'),
        title: '外观与声音',
        children: [
          ..._appearanceRows(state, android: true),
          ..._soundRows(state),
        ],
      ),
      _SettingsGroupCard(
        key: const ValueKey('settings-android-group-2'),
        title: '传输与同步',
        children: [
          ..._receiveRows(state, android: true),
          if (state.hasAutoSync) ..._autoSyncRows(state, android: true),
        ],
      ),
      _SettingsGroupCard(
        key: const ValueKey('settings-android-group-3'),
        title: '后台与关于',
        children: [
          ..._backgroundRows(state),
          _aboutRow(state),
        ],
      ),
    ];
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
    } catch (_) {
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
        final elevated = _elevated == true;
        final statusText = host.busy
            ? '启动中…'
            : host.running
                ? '串流中 · ${host.targetHeight}P · ${host.targetFps}Hz'
                : '未开启';
        final canPickDevice = !(host.running || host.busy);
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: Container(
              key: const ValueKey('remote-desktop-card'),
              decoration: BoxDecoration(
                color: context.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.line),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    child: Row(
                      children: [
                        Text(
                          '远程桌面',
                          style: TextStyle(
                            fontFamily: context.titleFont,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: context.ink,
                          ),
                        ),
                        const Spacer(),
                        Container(
                          key: const ValueKey('remote-status-badge'),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: context.chip,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: context.line),
                          ),
                          child: Text(
                            statusText,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: context.subtle,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, thickness: 1, color: context.line),
                  _RemoteRow(
                    label: '授权设备',
                    trailing: CleanSelectTrigger<String>(
                      key: const ValueKey('remote-device-select'),
                      options: [
                        for (final d in devices)
                          CleanOption<String>(
                            d.device.id,
                            '${d.device.name}${d.online ? '' : '（离线）'}',
                          ),
                      ],
                      value: current,
                      hint: devices.isEmpty ? '请先与手机配对' : '选择已配对的手机',
                      maxWidth: 230,
                      menuTitle: '选择授权设备',
                      onChanged: canPickDevice
                          ? (id) {
                              setState(() => _selection = id);
                              unawaited(host.setLastDevice(id));
                            }
                          : null,
                    ),
                  ),
                  Divider(height: 1, thickness: 1, color: context.line),
                  _RemoteRow(
                    label: '帧率',
                    trailing: CleanSlidingPill<int>(
                      key: const ValueKey('remote-fps-pill'),
                      options: const [
                        CleanOption<int>(60, '60'),
                        CleanOption<int>(90, '90'),
                        CleanOption<int>(120, '120'),
                      ],
                      value: host.targetFps,
                      itemWidth: 46,
                      height: 30,
                      onChanged: (value) => unawaited(host.setTargetFps(value)),
                    ),
                  ),
                  Divider(height: 1, thickness: 1, color: context.line),
                  _RemoteRow(
                    label: '分辨率',
                    trailing: CleanSlidingPill<int>(
                      key: const ValueKey('remote-resolution-pill'),
                      options: const [
                        CleanOption<int>(720, '720P'),
                        CleanOption<int>(1080, '1080P'),
                      ],
                      value: host.targetHeight,
                      itemWidth: 62,
                      height: 30,
                      onChanged: (value) =>
                          unawaited(host.setTargetHeight(value)),
                    ),
                  ),
                  Divider(height: 1, thickness: 1, color: context.line),
                  _RemoteRow(
                    label: '管理权限',
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          elevated ? '管理员' : '普通权限',
                          style: TextStyle(
                            fontSize: 12,
                            color: context.subtle,
                          ),
                        ),
                        if (!elevated) ...[
                          const SizedBox(width: 8),
                          OutlinedButton(
                            key: const ValueKey('remote-restart-elevated'),
                            style: _compactOutlinedStyle(context),
                            onPressed:
                                (host.busy || host.running || _restarting)
                                    ? null
                                    : _restartElevated,
                            child: const Text('管理员重启'),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (host.legacyCursorMarker) ...[
                    Divider(height: 1, thickness: 1, color: context.line),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                      child: Container(
                        key: const ValueKey('legacy-cursor-banner'),
                        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                        decoration: BoxDecoration(
                          color: context.chip,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: context.line),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '检测到旧版本光标替换标记',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: context.ink,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                OutlinedButton(
                                  key: const ValueKey('legacy-cursor-restore'),
                                  style: _compactOutlinedStyle(context),
                                  onPressed: _restoreLegacyCursor,
                                  child: const Text('恢复系统光标'),
                                ),
                              ],
                            ),
                            if (_cursorRestoreFailed)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  '恢复未成功，旧版标记已保留，可稍后重试。',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: context.danger,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          height: 42,
                          child: FilledButton(
                            key: const ValueKey('remote-toggle-button'),
                            style: FilledButton.styleFrom(
                              backgroundColor: context.ink,
                              foregroundColor: context.surface,
                              disabledBackgroundColor: context.chip,
                              disabledForegroundColor: context.subtle,
                              elevation: 0,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              textStyle: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            onPressed: host.busy || _restarting
                                ? null
                                : host.running
                                    ? host.stop
                                    : current == null
                                        ? null
                                        : () => host.start(current),
                            child: Text(
                              host.busy
                                  ? '启动中…'
                                  : host.running
                                      ? '关闭远程桌面'
                                      : '开启远程桌面',
                            ),
                          ),
                        ),
                        if (host.error != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Tooltip(
                              message: host.error!,
                              child: Text(
                                host.error!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: context.danger,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 16, 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        key: const ValueKey('cursor-manual-help'),
                        style: TextButton.styleFrom(
                          foregroundColor: context.subtle,
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          minimumSize: const Size(0, 26),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact,
                          textStyle: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        onPressed: _showCursorRecoveryHelp,
                        child: const Text('光标异常恢复'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 设置分组行：图标 · 标题（可带 ≤1 行短提示）· 右侧控件；可选下方内容。
/// 所有右侧控件都贴齐分组卡片同一条右基准线。
class _SettingRow extends StatelessWidget {
  const _SettingRow({
    this.icon,
    required this.title,
    this.hint,
    this.trailing,
    this.below,
  });

  final IconData? icon;
  final String title;
  final String? hint;
  final Widget? trailing;
  final Widget? below;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(builder: (context, box) {
          final maxControl = (box.maxWidth - 132).clamp(96.0, 360.0);
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 36),
              child: Row(
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 18, color: context.subtle),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: context.ink,
                          ),
                        ),
                        if (hint != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Text(
                              hint!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: context.subtle,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (trailing != null) ...[
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxControl),
                      child: trailing!,
                    ),
                  ],
                ],
              ),
            ),
          );
        }),
        if (below != null)
          Padding(
            padding: EdgeInsets.fromLTRB(icon != null ? 40 : 14, 0, 10, 8),
            child: below!,
          ),
      ],
    );
  }
}

class _CleanSwitch extends StatelessWidget {
  const _CleanSwitch({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Transform.scale(
      scale: 0.82,
      alignment: Alignment.centerRight,
      child: Switch(
        value: value,
        onChanged: onChanged,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return context.canvas.withValues(alpha: 0.6);
          }
          return states.contains(WidgetState.selected)
              ? context.surface
              : context.canvas;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return context.chip;
          }
          return states.contains(WidgetState.selected)
              ? context.ink
              : context.chip;
        }),
        trackOutlineColor: WidgetStatePropertyAll(context.line),
      ),
    );
  }
}

class _CompactSlider extends StatelessWidget {
  const _CompactSlider({
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.label,
    required this.onChanged,
  });

  final double value;
  final double min;
  final double max;
  final int divisions;
  final String label;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        trackHeight: 2.5,
        activeTrackColor: context.ink,
        inactiveTrackColor: context.line,
        thumbColor: context.ink,
        overlayColor: context.ink.withValues(alpha: 0.08),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
        valueIndicatorColor: context.ink,
        valueIndicatorTextStyle:
            TextStyle(color: context.surface, fontSize: 11),
      ),
      child: Slider(
        value: value,
        min: min,
        max: max,
        divisions: divisions,
        label: label,
        onChanged: onChanged,
      ),
    );
  }
}

class _SettingsGroupCard extends StatelessWidget {
  const _SettingsGroupCard({
    super.key,
    required this.title,
    required this.children,
  });

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final visible = [
      for (final child in children)
        if (!(child is SizedBox && child.height == 0)) child,
    ];
    return Container(
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
            child: Text(
              title,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: context.subtle,
                letterSpacing: 0.2,
              ),
            ),
          ),
          for (var i = 0; i < visible.length; i++) ...[
            if (i > 0) Divider(height: 1, thickness: 1, color: context.line),
            visible[i],
          ],
          const SizedBox(height: 2),
        ],
      ),
    );
  }
}

class _PcCategory {
  const _PcCategory(this.title, this.icon);

  final String title;
  final IconData icon;
}

const _pcCategories = [
  _PcCategory('账号设备', Icons.devices_other_outlined),
  _PcCategory('外观声音', Icons.palette_outlined),
  _PcCategory('传输同步', Icons.swap_horiz),
  _PcCategory('窗口启动', Icons.desktop_windows_outlined),
  _PcCategory('关于原传', Icons.info_outline_rounded),
];

class _SettingsNavItem extends StatelessWidget {
  const _SettingsNavItem({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? context.ink : context.subtle;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
          hoverColor: context.chip.withValues(alpha: 0.6),
          onTap: onTap,
          child: AnimatedContainer(
            duration: kCleanMotionDuration,
            curve: kCleanMotionCurve,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            decoration: BoxDecoration(
              color: selected ? context.chip : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Icon(icon, size: 18, color: color),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: color,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RemoteRow extends StatelessWidget {
  const _RemoteRow({required this.label, required this.trailing});

  final String label;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 32),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  color: context.ink,
                ),
              ),
            ),
            const SizedBox(width: 12),
            trailing,
          ],
        ),
      ),
    );
  }
}

ButtonStyle _compactOutlinedStyle(BuildContext context) =>
    OutlinedButton.styleFrom(
      foregroundColor: context.ink,
      disabledForegroundColor: context.subtle.withValues(alpha: 0.5),
      side: BorderSide(color: context.line),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      minimumSize: const Size(0, 30),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      shape: const StadiumBorder(),
      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
    );

ButtonStyle _compactTextStyle(BuildContext context, {Color? foreground}) =>
    TextButton.styleFrom(
      foregroundColor: foreground ?? context.subtle,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      minimumSize: const Size(0, 28),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
    );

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
