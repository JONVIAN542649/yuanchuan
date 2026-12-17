import 'dart:async';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../models/transfer_models.dart';
import '../services/app_state.dart';
import '../services/window_presenter.dart';
import '../theme/app_theme.dart';
import 'desktop_shell.dart' show DesktopChat;
import 'phone_recent_dialog.dart';
import 'window_mode_menu.dart';

/// 悬浮小窗：一个简洁的聊天窗口。
///
/// 顶部一行：设备头像下拉（多台设备时切换）· 名字 · 手机最新 / 展开 / 置顶；
/// 下面直接是聊天（和主窗口同一套：消息、拖文件发送、输入框）。
/// 顶部空白处可以拖动窗口，右键弹出形态菜单。
class QuickPanel extends StatefulWidget {
  const QuickPanel({required this.appState, super.key});

  final AppState appState;

  @override
  State<QuickPanel> createState() => _QuickPanelState();
}

class _QuickPanelState extends State<QuickPanel> {
  String? _deviceId;

  AppState get app => widget.appState;

  DiscoveredDevice? _current() {
    final devices = app.devices;
    if (devices.isEmpty) return null;
    for (final device in devices) {
      if (device.device.id == _deviceId) return device;
    }
    // 默认：有未读的 > 在线的 > 第一台。
    final unread = app.chatStore.devicesWithUnread;
    for (final device in devices) {
      if (unread.contains(device.device.id)) return device;
    }
    final online = devices.where((device) => device.online);
    return online.isNotEmpty ? online.first : devices.first;
  }

  Future<void> _pickDevice(BuildContext anchor) async {
    final box = anchor.findRenderObject();
    final overlay = Overlay.of(context).context.findRenderObject();
    if (box is! RenderBox || overlay is! RenderBox) return;
    final position =
        box.localToGlobal(Offset(0, box.size.height + 4), ancestor: overlay);
    final id = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
          Rect.fromPoints(position, position), Offset.zero & overlay.size),
      items: [
        for (final device in app.devices)
          PopupMenuItem(
            value: device.device.id,
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  margin: const EdgeInsets.only(right: 10),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: device.online
                        ? AppColors.success
                        : const Color(0xFF8B98A5),
                  ),
                ),
                Expanded(
                  child: Text(device.device.name,
                      overflow: TextOverflow.ellipsis),
                ),
                if (app.chatStore.devicesWithUnread.contains(device.device.id))
                  Container(
                    width: 7,
                    height: 7,
                    margin: const EdgeInsets.only(left: 8),
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: Color(0xFFE5484D),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
    if (id != null && mounted) setState(() => _deviceId = id);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([app, app.chatStore]),
      builder: (context, _) {
        final device = _current();
        return Material(
          color: context.canvas,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _PanelBar(
                appState: app,
                device: device,
                multiple: app.devices.length > 1,
                onPick: _pickDevice,
              ),
              Expanded(
                child: device == null
                    ? Center(
                        child: Text('还没有配对设备',
                            style: TextStyle(
                                fontSize: 13, color: context.subtle)),
                      )
                    : AnimatedSwitcher(
                        duration: const Duration(milliseconds: 260),
                        child: DesktopChat(
                          key: ValueKey(device.device.id),
                          appState: app,
                          device: device,
                          compact: true,
                        ),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _PanelBar extends StatelessWidget {
  const _PanelBar({
    required this.appState,
    required this.device,
    required this.multiple,
    required this.onPick,
  });

  final AppState appState;
  final DiscoveredDevice? device;
  final bool multiple;
  final Future<void> Function(BuildContext anchor) onPick;

  @override
  Widget build(BuildContext context) {
    final current = device;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) => WindowPresenter.startDragging(),
      onSecondaryTapDown: (details) =>
          showWindowMenuAt(context, appState, details.globalPosition),
      child: Container(
        height: 44,
        padding: const EdgeInsets.fromLTRB(10, 0, 4, 0),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: context.line)),
        ),
        child: Row(
          children: [
            Expanded(
              child: current == null
                  ? const SizedBox.shrink()
                  : Builder(
                      builder: (anchor) => Align(
                        alignment: Alignment.centerLeft,
                        child: Pressable(
                          scale: 0.96,
                          onTap: multiple
                              ? () => unawaited(onPick(anchor))
                              : null,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              DeviceAvatar(
                                size: 26,
                                icon: Icons.smartphone,
                                bytes: appState.deviceStore
                                    .avatarOf(current.device.id),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  current.device.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: context.ink,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: current.online
                                      ? AppColors.success
                                      : const Color(0xFF8B98A5),
                                ),
                              ),
                              if (multiple)
                                Icon(Icons.expand_more_rounded,
                                    size: 18, color: context.subtle),
                            ],
                          ),
                        ),
                      ),
                    ),
            ),
            if (current != null && current.device.platform != 'windows')
              _BarButton(
                icon: Icons.folder_open_rounded,
                tooltip: '手机最新',
                onTap: () => unawaited(showDialog<void>(
                  context: context,
                  builder: (_) =>
                      PhoneRecentDialog(appState: appState, device: current),
                )),
              ),
            _BarButton(
              icon: Icons.open_in_full_rounded,
              tooltip: '打开主窗口',
              onTap: () => appState.setDisplayMode(DisplayMode.full,
                  restorePosition: true),
            ),
            _BarButton(
              icon: appState.desktopPinned
                  ? Icons.push_pin_rounded
                  : Icons.push_pin_outlined,
              tooltip: appState.desktopPinned ? '取消置顶' : '窗口置顶',
              onTap: () => unawaited(appState.toggleDesktopPinned()),
            ),
          ],
        ),
      ),
    );
  }
}

class _BarButton extends StatelessWidget {
  const _BarButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: Pressable(
        scale: 0.85,
        onTap: onTap,
        child: SizedBox(
          width: 34,
          height: 34,
          child: Icon(icon, size: 18, color: context.subtle),
        ),
      ),
    );
  }
}
