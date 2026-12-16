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
import '../theme/app_theme.dart';
import '../theme/fonts.dart';
import '../theme/smooth_scroll.dart';

import '../services/app_state.dart';
import '../services/autostart_service.dart';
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
  bool _floatingEnabled = false;
  bool _bootAutostart = false;
  bool _hideRecents = false;
  final _scroll = SmoothScrollController();
  bool _awaitingOverlayPermission = false;

  @override
  void initState() {
    super.initState();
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
      widget.appState.gateway.isFloatingWindowEnabled(),
      widget.appState.gateway.isBootAutostartEnabled(),
      widget.appState.gateway.isHideFromRecents(),
    ]);
    var floating = results[0];
    if (_awaitingOverlayPermission &&
        await widget.appState.gateway.hasOverlayPermission()) {
      await widget.appState.gateway.setFloatingWindow(true);
      floating = true;
      _awaitingOverlayPermission = false;
    }
    if (mounted) {
      setState(() {
        _floatingEnabled = floating;
        _bootAutostart = results[1];
        _hideRecents = results[2];
      });
    }
  }

  Future<void> _toggleFloatingWindow(bool value) async {
    final gateway = widget.appState.gateway;
    try {
      if (value) {
        final granted = await gateway.hasOverlayPermission();
        if (!granted) {
          _awaitingOverlayPermission = true;
          await gateway.requestOverlayPermission();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('请在系统页面允许“显示在其他应用上层”，返回后再打开开关'),
            ));
          }
          return;
        }
        await gateway.setFloatingWindow(true);
      } else {
        await gateway.setFloatingWindow(false);
      }
      if (mounted) setState(() => _floatingEnabled = value);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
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
          const SnackBar(content: Text('当前已是最新版本')),
        );
      } else {
        await showDialog<void>(
          context: context,
          builder: (_) => UpdateDialog(release: release, beforeInstall: widget.appState.flushPending),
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
    final result = await showDialog<(int, int)>(
      context: context,
      builder: (_) => const _HotkeyRecorder(),
    );
    if (result == null || !mounted) return;
    final ok =
        await widget.appState.setScreenshotHotkey(result.$1, result.$2);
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
    final sections = <Widget>[
      // ── 个人 ──
      _Section(
        title: '个人资料',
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
                    size: 52,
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
                decoration: InputDecoration(
                    labelText: '昵称',
                    hintText: state.defaultDeviceName,
                    suffixIcon: const HelpTip('对方看到的名字。留空时显示机型')),
              ),
            ),
            const SizedBox(width: 12),
            FilledButton(
              onPressed: () async {
                await state.renameDevice(nameController.text);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已保存')));
                }
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
      // ── 配对新设备 ──
      _Section(
        title: '配对新设备',
        child: Row(
          children: [
            if (android) ...[
              Expanded(
                child: FilledButton.icon(
                  onPressed: () => unawaited(openScanner(context, state)),
                  icon: const Icon(Icons.qr_code_scanner, size: 18),
                  label: const Text('扫码配对'),
                ),
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              // 和“扫码配对”同一种按钮，颜色一致。
              child: FilledButton.icon(
                onPressed: () => unawaited(showPairingDialog(context, state)),
                icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                label: const Text('本机配对码',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
          ],
        ),
      ),
      // ── 外观 ──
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
                  icon: Icons.contrast_rounded,
                  title: '主题',
                  trailing: SegmentedButton<ThemeMode>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(
                        visualDensity: VisualDensity.compact),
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
              _Row(
                icon: Icons.format_size,
                title: '字体大小',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if ((scale - 1.0).abs() > 0.001)
                      TextButton(
                        style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact),
                        onPressed: () => unawaited(state.setFontScale(1.0)),
                        child: const Text('恢复默认',
                            style: TextStyle(fontSize: 12)),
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
                max: 1.4,
                divisions: 11,
                label: '${(scale * 100).round()}%',
                onChanged: (value) => unawaited(state.setFontScale(value)),
              ),
              ValueListenableBuilder<String?>(
                valueListenable: state.fontFamilyNotifier,
                builder: (context, family, _) => _Row(
                  icon: Icons.font_download_outlined,
                  title: '字体',
                  trailing: DropdownButton<String?>(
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
                  ),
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
                    title: '需要“所有文件访问”权限',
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
              title: '接收前询问',
              help: '每次有新文件发来都弹窗确认，60 秒不处理自动拒绝。关闭则自动接收',
              value: state.askBeforeReceive,
              onChanged: (value) => state.setAskBeforeReceive(value),
            ),
            _SwitchRow(
              icon: Icons.content_paste_go_rounded,
              title: '收到内容自动复制',
              value: state.autoCopyReceived,
              onChanged: (value) async {
                await state.setAutoCopyReceived(value);
                if (mounted) setState(() {});
              },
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
                title: '截图快捷键',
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
                title: '鼠标侧键截图',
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
      // ── 同步到电脑（手机） ──
      if (android)
        _Section(
          title: '同步到电脑',
          child: Column(
            children: [
              _SwitchRow(
                icon: Icons.content_paste_rounded,
                title: '剪贴板文字',
                value: state.autoSync.clipboardEnabled,
                onChanged: (value) async {
                  await state.setSyncClipboard(value);
                  if (context.mounted) setState(() {});
                },
              ),
              _SwitchRow(
                icon: Icons.image_outlined,
                title: '下载的图片',
                value: state.autoSync.imagesEnabled,
                onChanged: (value) async {
                  await state.setSyncImages(value);
                  if (context.mounted) setState(() {});
                },
              ),
              _SwitchRow(
                icon: Icons.download_rounded,
                title: '同步下载文件',
                help: '连接期间，下载目录及其子文件夹（微信、QQ、浏览器等）新下载的文件自动发到电脑；安装包和下载中的临时文件除外',
                value: state.autoSync.filesEnabled,
                onChanged: (value) async {
                  await state.setSyncFiles(value);
                  if (context.mounted) setState(() {});
                },
              ),
              _Row(
                icon: Icons.computer_outlined,
                title: '同步到',
                help: '多台电脑同时在线时必须指定，避免发错设备',
                trailing: DropdownButton<String>(
                  value: () {
                    final preferred = state.autoSync.preferredTargetId;
                    final ids = {
                      for (final device in state.deviceStore.devices) device.id,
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
            ],
          ),
        ),
      // ── 悬浮与后台（手机） ──
      if (android)
        _Section(
          title: '悬浮球与后台',
          child: Column(
            children: [
              _SwitchRow(
                icon: Icons.bubble_chart_outlined,
                title: '桌面悬浮球',
                help: '点一下：截屏发给电脑。双击：打开原传。长按：开始录屏，再点一下结束，录好自动发给电脑。拖动可以移位置',
                value: _floatingEnabled,
                onChanged: _toggleFloatingWindow,
              ),
              _SwitchRow(
                icon: Icons.power_settings_new_rounded,
                title: '开机后台启动',
                value: _bootAutostart,
                onChanged: _toggleBootAutostart,
              ),
              _SwitchRow(
                icon: Icons.visibility_off_outlined,
                title: '在最近任务中隐藏',
                help: '开启后多任务界面里看不到原传，后台照常接收文件。从桌面图标、通知或悬浮球都能打开',
                value: _hideRecents,
                onChanged: (value) async {
                  await widget.appState.gateway.setHideFromRecents(value);
                  if (mounted) setState(() => _hideRecents = value);
                },
              ),
            ],
          ),
        ),
      // ── 远程桌面（电脑） ──
      // ── 窗口与启动（电脑） ──
      if (!android)
        _Section(
          title: '窗口与启动',
          child: Column(
            children: [
              _Row(
                icon: Icons.picture_in_picture_alt_outlined,
                title: '窗口形态',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    OutlinedButton(
                      onPressed: () => state.setDisplayMode(DisplayMode.panel),
                      child: const Text('小窗'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: () => state.setDisplayMode(DisplayMode.bar),
                      child: const Text('悬浮条'),
                    ),
                  ],
                ),
              ),
              _SwitchRow(
                icon: Icons.power_settings_new_rounded,
                title: '开机自启动',
                value: _autostartEnabled ?? false,
                onChanged: _autostartEnabled == null ? null : _toggleAutostart,
              ),
              if (_autostartEnabled == true)
                _Row(
                  icon: Icons.launch_outlined,
                  title: '启动后',
                  help: '静默驻托盘：不弹窗口，点托盘图标唤出。悬浮条：常驻桌面右下角',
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
            ],
          ),
        ),
      // ── 设备 ──
      _Section(
        title: '已配对设备',
        child: state.deviceStore.devices.isEmpty
            ? Text('暂无', style: TextStyle(color: context.subtle))
            : Column(
                children: [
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
      // ── 关于 ──
      _Section(
        title: '关于',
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

/// 远程桌面（内置 Apollo）：显示状态，一键安装 / 修复。
/// 点左下角头像弹出的“个人资料”窗口：换头像、改昵称。
Future<void> showProfileDialog(BuildContext context, AppState appState) =>
    showDialog<void>(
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
  late final _name =
      TextEditingController(text: widget.appState.identityService.identity.name);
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
    final picked =
        await FilePicker.platform.pickFiles(type: FileType.image, withData: true);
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
  /// 上次查到的状态，跨页面保留：再打开这一页直接显示上次的样子，不闪“检查中”。
  static RemoteStatus? _lastStatus;

  late RemoteStatus? _status = _lastStatus ?? _quickStatus();
  bool _busy = false;

  RemoteDesktopService get _service => RemoteDesktopService.instance;

  /// 不联网、只看文件：先把“装没装”定下来，布局一开始就是最终的样子。
  RemoteStatus? _quickStatus() {
    if (!_service.supported) return RemoteStatus.unsupported;
    if (!_service.installed) {
      return _service.installerAvailable
          ? RemoteStatus.notInstalled
          : RemoteStatus.installerMissing;
    }
    return null; // 已安装：开没开要再探一下，按钮位置不变
  }

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final status = await _service.status();
    _lastStatus = status;
    if (mounted && status != _status) setState(() => _status = status);
  }

  Future<void> _run(Future<String?> Function() action, String done) async {
    setState(() => _busy = true);
    final error = await action();
    await _refresh();
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(error ?? done)));
  }

  Future<void> _enterPin() async {
    final controller = TextEditingController();
    final pin = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('输入 PIN'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 4,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(hintText: '手机上显示的 4 位数字'),
          onSubmitted: (text) => Navigator.pop(dialogContext, text),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('配对'),
          ),
        ],
      ),
    );
    if (pin == null || pin.trim().isEmpty) return;
    await _run(() => _service.submitPin(pin.trim(), '手机'), '配对成功');
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    // 装没装只看文件，不等网络探测：行数一开始就固定。
    final installed = _service.installed;
    final running = status == RemoteStatus.running;
    return _Section(
      title: '远程桌面',
      help: '躺在床上用手机流畅操控这台电脑（最高 120 帧，只在局域网 / 热点里传，不耗流量）。'
          '基于开源项目 Apollo（GPL-3.0）。第一次安装需要在 Windows 弹窗里点“是”，会顺带装一个虚拟显示器驱动。',
      child: Column(
        children: [
          _Row(
            icon: Icons.desktop_windows_outlined,
            title: '状态',
            trailing: Text(status?.label ?? '检查中…',
                style: TextStyle(
                    fontSize: 13,
                    color: status == RemoteStatus.running
                        ? AppColors.success
                        : context.subtle)),
          ),
          if (installed)
            _Row(
              icon: Icons.power_settings_new_rounded,
              title: status == null ? '服务' : (running ? '服务已开启' : '服务已关闭'),
              help: '不会开机自动运行。要用手机远程控制时在这里开启，用完关闭，不占资源',
              trailing: status == null
                  ? const SizedBox(
                      width: 64,
                      height: 40,
                      child: Center(
                          child: SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2))))
                  : running
                  ? OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => unawaited(_run(_service.stop, '已关闭')),
                      child: const Text('关闭'),
                    )
                  : FilledButton(
                      onPressed: _busy
                          ? null
                          : () => unawaited(_run(_service.start, '已开启，手机上可以连了')),
                      child: Text(_busy ? '处理中…' : '开启'),
                    ),
            ),
          if (installed && running)
            _Row(
              icon: Icons.pin_outlined,
              title: '输入手机上的 PIN',
              help: '手机远程桌面 App 第一次连这台电脑时会显示 4 位数字，在这里填进去就配对好了。'
                  '（之后手机端原传会自动完成这一步）',
              trailing: OutlinedButton(
                onPressed: _busy ? null : () => unawaited(_enterPin()),
                child: const Text('输入'),
              ),
            ),
          _Row(
            icon: installed ? Icons.build_outlined : Icons.download_rounded,
            title: installed ? '重新配置' : '安装远程桌面组件',
            help: installed
                ? '连不上、开不了或者配对失败时点一下：重新写入设置（需要授权一次）'
                : '约 17MB，安装包已随原传一起下载好，不用联网',
            trailing: FilledButton(
              onPressed: _busy ||
                      status == null ||
                      status == RemoteStatus.installerMissing ||
                      status == RemoteStatus.unsupported
                  ? null
                  : () => unawaited(installed
                      ? _run(_service.repair, '已重新配置')
                      : _run(_service.install, '安装完成，点“开启”就能用了')),
              child: Text(installed ? '修复' : (_busy ? '处理中…' : '安装')),
            ),
          ),
        ],
      ),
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
          SizedBox(
            // 每行同样高、右侧控件统一贴右：开关、下拉、按钮上下对齐。
            height: 48,
            child: Row(
            children: [
              Icon(icon, size: 20, color: context.subtle),
              const SizedBox(width: 12),
              // 标题 + ? 占满左边剩余空间，右侧控件就会贴着卡片右边。
              // （以前 Flexible 和 Spacer 平分剩余宽度，控件被推到中间偏右。）
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                              color: context.ink)),
                    ),
                    if (help != null) HelpTip(help!),
                  ],
                ),
              ),
              if (trailing != null)
                Align(alignment: Alignment.centerRight, child: trailing!),
            ],
          ),
          ),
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
        trailing: Switch(
          value: value,
          onChanged: onChanged,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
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
                if (help != null) HelpTip(help!),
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
          fontSize: 12.5, height: 1.45, color: Colors.white, fontWeight: FontWeight.w400),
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
