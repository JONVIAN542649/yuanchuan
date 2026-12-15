import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/chat_models.dart';
import '../models/transfer_models.dart';
import '../services/app_state.dart';
import '../services/speed_monitor.dart';
import '../services/update_service.dart';
import '../services/window_presenter.dart';
import '../theme/app_theme.dart';
import 'devices_page.dart' show showPairingDialog, firewallBanner;
import 'open_util.dart';
import 'settings_page.dart';
import 'update_page.dart';
import 'window_mode_menu.dart';

// 电脑端主界面（0.6 重做）。
//
// 结构：左侧窄栏（置顶 / 窗口形态 / 消息 / 设置 / 本机头像）
//      + 会话列表（设备即会话，显示最后一条消息）
//      + 聊天区（参考 Claude：收到的消息不加气泡，自己发的是浅灰圆角块）。
// 窗口窄于 780 时退化为单栏：列表 ⇄ 聊天。
// 手机端仍走原来的 HomePage，不受影响。

const _ease = Curves.easeOutCubic;

Widget _stackLayout(Widget? current, List<Widget> previous) => Stack(
      fit: StackFit.expand,
      children: [...previous, if (current != null) current],
    );

enum _Pane { chats, settings }

class DesktopShell extends StatefulWidget {
  const DesktopShell({required this.appState, super.key});

  final AppState appState;

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  _Pane _pane = _Pane.chats;
  String? _selectedId;
  bool _autoPicked = false;

  AppState get app => widget.appState;
  bool _updateShown = false;

  @override
  void initState() {
    super.initState();
    final from = updatedFromVersion;
    if (from != null) {
      updatedFromVersion = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已从 $from 更新到 $appVersion')));
      });
    }
    if (updateFailedOnLaunch) {
      updateFailedOnLaunch = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('自动更新没有成功'),
            content: const Text('这次请从 GitHub Releases 手动下载新版覆盖。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('知道了'),
              ),
            ],
          ),
        );
      });
    }
    app.onUpdateAvailable = (release) {
      if (_updateShown || !mounted) return;
      _updateShown = true;
      showDialog<void>(
        context: context,
        builder: (_) => UpdateDialog(release: release),
      );
    };
  }

  @override
  void dispose() {
    app.onUpdateAvailable = null;
    super.dispose();
  }

  DiscoveredDevice? _find(String? id) {
    if (id == null) return null;
    for (final device in app.devices) {
      if (device.device.id == id) return device;
    }
    return null;
  }

  /// 宽屏首次打开时自动选中一台（优先在线的），省一次点击。
  void _autoPick(bool narrow) {
    if (_autoPicked || narrow) return;
    final devices = app.devices;
    if (devices.isEmpty) return;
    _autoPicked = true;
    final online = devices.where((device) => device.online);
    _selectedId =
        (online.isNotEmpty ? online.first : devices.first).device.id;
  }

  void _open(String id) => setState(() {
        _selectedId = id;
        _pane = _Pane.chats;
      });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.canvas,
      body: LayoutBuilder(builder: (context, constraints) {
        final narrow = constraints.maxWidth < 780;
        _autoPick(narrow);
        final selected = _find(_selectedId);
        final Widget content;
        if (_pane == _Pane.settings) {
          content = KeyedSubtree(
            key: const ValueKey('settings'),
            child: _SettingsPane(appState: app),
          );
        } else if (narrow) {
          content = selected == null
              ? KeyedSubtree(
                  key: const ValueKey('list'),
                  child: _ConversationList(
                      appState: app, selectedId: null, onOpen: _open),
                )
              : KeyedSubtree(
                  key: ValueKey('chat-${selected.device.id}'),
                  child: DesktopChat(
                    appState: app,
                    device: selected,
                    onBack: () => setState(() => _selectedId = null),
                  ),
                );
        } else {
          content = KeyedSubtree(
            key: const ValueKey('split'),
            child: Row(
              children: [
                SizedBox(
                  width: 300,
                  child: _ConversationList(
                    appState: app,
                    selectedId: selected?.device.id,
                    onOpen: _open,
                  ),
                ),
                VerticalDivider(width: 1, thickness: 1, color: context.line),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 300),
                    switchInCurve: _ease,
                    switchOutCurve: Curves.easeInCubic,
                    layoutBuilder: _stackLayout,
                    transitionBuilder: (child, animation) => FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween(
                                begin: const Offset(0.015, 0),
                                end: Offset.zero)
                            .animate(animation),
                        child: child,
                      ),
                    ),
                    child: selected == null
                        ? const _NoSelection(key: ValueKey('none'))
                        : DesktopChat(
                            key: ValueKey(selected.device.id),
                            appState: app,
                            device: selected,
                          ),
                  ),
                ),
              ],
            ),
          );
        }
        return Row(
          children: [
            _Rail(
              appState: app,
              pane: _pane,
              unread: app.chatStore.devicesWithUnread.isNotEmpty,
              onSelect: (pane) => setState(() => _pane = pane),
            ),
            VerticalDivider(width: 1, thickness: 1, color: context.line),
            Expanded(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 340),
                switchInCurve: _ease,
                switchOutCurve: Curves.easeInCubic,
                layoutBuilder: _stackLayout,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: ScaleTransition(
                    scale: Tween(begin: 0.985, end: 1.0).animate(animation),
                    child: child,
                  ),
                ),
                child: content,
              ),
            ),
          ],
        );
      }),
    );
  }
}

// ───────────────────────── 左侧窄栏 ─────────────────────────

class _Rail extends StatelessWidget {
  const _Rail({
    required this.appState,
    required this.pane,
    required this.unread,
    required this.onSelect,
  });

  final AppState appState;
  final _Pane pane;
  final bool unread;
  final ValueChanged<_Pane> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 64,
      color: context.canvas,
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        children: [
          // 原来右上角的两个按钮，放到左上角（替代原传图标）。
          _RailButton(
            icon: Icons.push_pin_outlined,
            activeIcon: Icons.push_pin_rounded,
            tooltip: appState.desktopPinned ? '取消置顶' : '窗口置顶',
            active: appState.desktopPinned,
            onTap: () => unawaited(appState.toggleDesktopPinned()),
          ),
          Builder(
            builder: (buttonContext) => _RailButton(
              icon: Icons.picture_in_picture_alt_outlined,
              tooltip: '切换窗口形态',
              onTap: () {
                final box = buttonContext.findRenderObject();
                if (box is! RenderBox) return;
                unawaited(showWindowMenuAt(
                  buttonContext,
                  appState,
                  box.localToGlobal(Offset(box.size.width - 8, 4)),
                ));
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: SizedBox(
              width: 28,
              child: Divider(height: 1, thickness: 1, color: context.line),
            ),
          ),
          _RailButton(
            icon: Icons.chat_bubble_outline_rounded,
            activeIcon: Icons.chat_bubble_rounded,
            tooltip: '消息',
            selected: pane == _Pane.chats,
            badge: unread,
            onTap: () => onSelect(_Pane.chats),
          ),
          const Spacer(),
          _RailButton(
            icon: Icons.tune_outlined,
            activeIcon: Icons.tune_rounded,
            tooltip: '设置',
            selected: pane == _Pane.settings,
            onTap: () => onSelect(_Pane.settings),
          ),
          const SizedBox(height: 10),
          Tooltip(
            message: appState.identityService.identity.name,
            waitDuration: const Duration(milliseconds: 400),
            child: Pressable(
              scale: 0.88,
              onTap: () => onSelect(_Pane.settings),
              child: DeviceAvatar(
                size: 34,
                icon: Icons.computer,
                bytes: appState.selfAvatarBytes,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RailButton extends StatefulWidget {
  const _RailButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.activeIcon,
    this.selected = false,
    this.active = false,
    this.badge = false,
  });

  final IconData icon;
  final IconData? activeIcon;
  final String tooltip;
  final VoidCallback onTap;
  final bool selected;
  final bool active;
  final bool badge;

  @override
  State<_RailButton> createState() => _RailButtonState();
}

class _RailButtonState extends State<_RailButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final on = widget.selected || widget.active;
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: Pressable(
          scale: 0.86,
          onTap: widget.onTap,
          child: SizedBox(
            width: 64,
            height: 48,
            child: Stack(
              alignment: Alignment.center,
              children: [
                // 选中指示条：从左边缘弹出。
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 360),
                      curve: Curves.easeOutBack,
                      width: 3,
                      height: widget.selected ? 22 : (_hover ? 8 : 0),
                      decoration: BoxDecoration(
                        color: context.ink,
                        borderRadius: const BorderRadius.horizontal(
                            right: Radius.circular(3)),
                      ),
                    ),
                  ),
                ),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  curve: _ease,
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: on
                        ? context.chip
                        : (_hover
                            ? context.chipHover.withValues(alpha: 0.7)
                            : Colors.transparent),
                    borderRadius: BorderRadius.circular(on ? 14 : 12),
                  ),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 260),
                    transitionBuilder: (child, animation) => ScaleTransition(
                      scale: CurvedAnimation(
                          parent: animation, curve: Curves.easeOutBack),
                      child: FadeTransition(opacity: animation, child: child),
                    ),
                    child: Icon(
                      on ? (widget.activeIcon ?? widget.icon) : widget.icon,
                      key: ValueKey(on),
                      size: 21,
                      color: on || _hover ? context.ink : context.subtle,
                    ),
                  ),
                ),
                Positioned(
                  top: 9,
                  right: 15,
                  child: AnimatedScale(
                    scale: widget.badge ? 1 : 0,
                    duration: const Duration(milliseconds: 320),
                    curve: Curves.easeOutBack,
                    child: Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE5484D),
                        shape: BoxShape.circle,
                        border: Border.all(color: context.canvas, width: 1.5),
                      ),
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

// ───────────────────────── 会话列表 ─────────────────────────

class _PaneHeader extends StatelessWidget {
  const _PaneHeader({required this.title, this.trailing = const []});

  final String title;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 18, 12, 10),
      child: Row(
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
              color: context.ink,
            ),
          ),
          const Spacer(),
          ...trailing,
        ],
      ),
    );
  }
}

class _ConversationList extends StatelessWidget {
  const _ConversationList({
    required this.appState,
    required this.selectedId,
    required this.onOpen,
  });

  final AppState appState;
  final String? selectedId;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context) {
    final devices = appState.devices;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PaneHeader(
          title: '消息',
          trailing: [
            _IconAction(
              icon: Icons.add_rounded,
              tooltip: '配对新设备',
              onTap: () => unawaited(showPairingDialog(context, appState)),
            ),
          ],
        ),
        if (appState.showFirewallWarning)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: firewallBanner(appState),
          ),
        Expanded(
          child: devices.isEmpty
              ? _EmptyDevices(appState: appState)
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(10, 2, 10, 16),
                  itemCount: devices.length,
                  itemBuilder: (context, index) {
                    final device = devices[index];
                    return Entrance(
                      key: ValueKey(device.device.id),
                      delay: Duration(milliseconds: 45 * (index < 8 ? index : 8)),
                      child: _ConversationTile(
                        appState: appState,
                        device: device,
                        selected: device.device.id == selectedId,
                        onTap: () => onOpen(device.device.id),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _ConversationTile extends StatefulWidget {
  const _ConversationTile({
    required this.appState,
    required this.device,
    required this.selected,
    required this.onTap,
  });

  final AppState appState;
  final DiscoveredDevice device;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_ConversationTile> createState() => _ConversationTileState();
}

class _ConversationTileState extends State<_ConversationTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final app = widget.appState;
    final device = widget.device;
    final id = device.device.id;
    final messages = app.chatStore.messagesOf(id);
    final last = messages.isEmpty ? null : messages.last;
    final unread = app.chatStore.devicesWithUnread.contains(id);
    final selected = widget.selected;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onSecondaryTapDown: (details) => unawaited(
            _deviceMenu(context, app, device, details.globalPosition)),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: _ease,
          margin: const EdgeInsets.symmetric(vertical: 2),
          padding: EdgeInsets.fromLTRB(_hover && !selected ? 15 : 12, 10, 12, 10),
          decoration: BoxDecoration(
            color: selected
                ? context.chip
                : (_hover
                    ? context.chipHover.withValues(alpha: 0.55)
                    : Colors.transparent),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              _AvatarWithPresence(
                appState: app,
                device: device,
                size: 44,
                ringColor: selected ? context.chip : context.canvas,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            device.device.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: context.ink,
                            ),
                          ),
                        ),
                        if (last != null)
                          Text(
                            _shortTime(last.timestamp),
                            style:
                                TextStyle(fontSize: 11.5, color: context.subtle),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            last == null ? '' : _preview(last),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: last?.status == ChatStatus.failed
                                  ? Colors.red.shade400
                                  : context.subtle,
                            ),
                          ),
                        ),
                        AnimatedScale(
                          scale: unread ? 1 : 0,
                          duration: const Duration(milliseconds: 320),
                          curve: Curves.easeOutBack,
                          child: Container(
                            width: 8,
                            height: 8,
                            margin: const EdgeInsets.only(left: 8),
                            decoration: const BoxDecoration(
                              color: Color(0xFFE5484D),
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AvatarWithPresence extends StatelessWidget {
  const _AvatarWithPresence({
    required this.appState,
    required this.device,
    required this.size,
    required this.ringColor,
  });

  final AppState appState;
  final DiscoveredDevice device;
  final double size;
  final Color ringColor;

  @override
  Widget build(BuildContext context) {
    final dot = size * 0.3;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          DeviceAvatar(
            size: size,
            icon: _deviceIcon(appState, device),
            bytes: appState.deviceStore.avatarOf(device.device.id),
          ),
          // 绿点 = 在线，灰点 = 离线；不再额外写文字。
          Positioned(
            right: -1,
            bottom: -1,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 320),
              width: dot,
              height: dot,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: device.online
                    ? AppColors.success
                    : const Color(0xFF8B98A5),
                border: Border.all(color: ringColor, width: 2.5),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyDevices extends StatelessWidget {
  const _EmptyDevices({required this.appState});

  final AppState appState;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Entrance(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.devices_other_rounded,
                size: 44, color: context.subtle.withValues(alpha: 0.5)),
            const SizedBox(height: 12),
            Text('还没有配对设备',
                style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: context.ink)),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () => unawaited(showPairingDialog(context, appState)),
              icon: const Icon(Icons.qr_code, size: 18),
              label: const Text('显示配对码'),
            ),
          ],
        ),
      ),
    );
  }
}

class _NoSelection extends StatelessWidget {
  const _NoSelection({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.forum_outlined,
              size: 46, color: context.subtle.withValues(alpha: 0.45)),
          const SizedBox(height: 12),
          Text('选择一台设备',
              style: TextStyle(fontSize: 14, color: context.subtle)),
        ],
      ),
    );
  }
}

class _SettingsPane extends StatelessWidget {
  const _SettingsPane({required this.appState});

  final AppState appState;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _PaneHeader(title: '设置'),
        Expanded(child: SettingsPage(appState: appState)),
      ],
    );
  }
}

// ───────────────────────── 聊天区 ─────────────────────────

class DesktopChat extends StatefulWidget {
  const DesktopChat({
    required this.appState,
    required this.device,
    this.onBack,
    super.key,
  });

  final AppState appState;
  final DiscoveredDevice device;
  final VoidCallback? onBack;

  @override
  State<DesktopChat> createState() => _DesktopChatState();
}

class _DesktopChatState extends State<DesktopChat> {
  final _input = TextEditingController();
  late final FocusNode _focus = FocusNode(onKeyEvent: (node, event) {
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter) &&
        !HardwareKeyboard.instance.isShiftPressed) {
      unawaited(_sendText());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  });
  final _scroll = ScrollController();
  bool _dragging = false;
  bool _showJump = false;
  bool _focused = false;

  AppState get app => widget.appState;
  String get _id => widget.device.device.id;

  @override
  void initState() {
    super.initState();
    app.chatStore.addListener(_onStore);
    _scroll.addListener(_onScroll);
    _focus.addListener(() {
      if (mounted && _focus.hasFocus != _focused) {
        setState(() => _focused = _focus.hasFocus);
      }
    });
    _markRead();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    app.chatStore.removeListener(_onStore);
    _scroll.dispose();
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onStore() {
    if (!mounted) return;
    setState(() {});
    _markRead();
  }

  void _markRead() {
    if (!app.chatStore.devicesWithUnread.contains(_id)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) app.chatStore.markOpened(_id);
    });
  }

  void _onScroll() {
    final show = _scroll.hasClients && _scroll.offset > 320;
    if (show != _showJump) setState(() => _showJump = show);
  }

  /// 列表是倒序的（reverse），offset 0 就是最新消息：打开即在最底部。
  void _toBottom() {
    if (!_scroll.hasClients) return;
    unawaited(_scroll.animateTo(0,
        duration: const Duration(milliseconds: 420), curve: _ease));
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(text), duration: const Duration(seconds: 2)));
  }

  Future<void> _sendText() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    _input.clear();
    setState(() {});
    try {
      await app.chatStore.sendText(widget.device, text);
    } catch (error) {
      _toast('$error');
    }
    _toBottom();
  }

  Future<void> _sendItems(Future<List<TransferItem>> Function() pick) async {
    try {
      final items = await pick();
      if (items.isEmpty) return;
      await app.chatStore.sendFiles(widget.device, items);
      _toBottom();
    } catch (error) {
      _toast('$error');
    }
  }

  Future<void> _screenshot() async {
    await app.captureAndSendScreenshot(widget.device);
    _toBottom();
  }

  @override
  Widget build(BuildContext context) {
    final messages = app.chatStore.messagesOf(_id);
    final name = widget.device.device.name;
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (details) {
        setState(() => _dragging = false);
        final paths = [for (final file in details.files) file.path];
        if (paths.isNotEmpty) {
          unawaited(_sendItems(() => app.gateway.itemsFromPaths(paths)));
        }
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          Column(
            children: [
              _ChatHeader(
                appState: app,
                device: widget.device,
                onBack: widget.onBack,
              ),
              Expanded(
                child: messages.isEmpty
                    ? _EmptyChat(appState: app, device: widget.device)
                    : Stack(
                        children: [
                          Positioned.fill(child: _messageList(messages)),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 14,
                            child: Center(
                              child: IgnorePointer(
                                ignoring: !_showJump,
                                child: AnimatedSlide(
                                  offset: _showJump
                                      ? Offset.zero
                                      : const Offset(0, 0.8),
                                  duration: const Duration(milliseconds: 320),
                                  curve: Curves.easeOutBack,
                                  child: AnimatedOpacity(
                                    opacity: _showJump ? 1 : 0,
                                    duration: const Duration(milliseconds: 200),
                                    child: _JumpButton(onTap: _toBottom),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
              _composer(name),
            ],
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: _dragging ? 1 : 0,
                duration: const Duration(milliseconds: 180),
                child: AnimatedScale(
                  scale: _dragging ? 1 : 0.97,
                  duration: const Duration(milliseconds: 260),
                  curve: _ease,
                  child: _DropOverlay(name: name),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _messageList(List<ChatMessage> messages) {
    return ListView.custom(
      controller: _scroll,
      reverse: true,
      padding: const EdgeInsets.fromLTRB(0, 12, 0, 20),
      childrenDelegate: SliverChildBuilderDelegate(
        (context, i) {
          final index = messages.length - 1 - i;
          final message = messages[index];
          final previous = index > 0 ? messages[index - 1] : null;
          final newDay =
              previous == null || !_sameDay(previous.timestamp, message.timestamp);
          final grouped = previous != null &&
              !newDay &&
              previous.direction == message.direction &&
              message.timestamp.difference(previous.timestamp).inMinutes < 3;
          return KeyedSubtree(
            key: ValueKey(message.id),
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (newDay) _DateDivider(time: message.timestamp),
                      _MessageView(
                        appState: app,
                        message: message,
                        grouped: grouped,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
        childCount: messages.length,
        // 有新消息插到底部时，按 id 找回原来的条目，已有消息的状态
        // （进场动画、悬停）不会被打乱重播。
        findChildIndexCallback: (key) {
          if (key is! ValueKey<String>) return null;
          final index = messages.indexWhere((m) => m.id == key.value);
          return index < 0 ? null : messages.length - 1 - index;
        },
      ),
    );
  }

  Widget _composer(String name) {
    final canSend = _input.text.trim().isNotEmpty;
    final dark = context.isDark;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 6, 24, 18),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 772),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 240),
            curve: _ease,
            padding: const EdgeInsets.fromLTRB(18, 12, 10, 10),
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: _focused
                    ? context.ink.withValues(alpha: dark ? 0.35 : 0.22)
                    : context.line,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(
                      alpha: dark
                          ? (_focused ? 0.55 : 0.35)
                          : (_focused ? 0.10 : 0.05)),
                  blurRadius: _focused ? 30 : 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: _input,
                  focusNode: _focus,
                  minLines: 1,
                  maxLines: 8,
                  keyboardType: TextInputType.multiline,
                  onChanged: (_) => setState(() {}),
                  style: TextStyle(
                      fontSize: 14.5, height: 1.5, color: context.ink),
                  decoration: InputDecoration(
                    hintText: '发消息给 $name',
                    hintStyle: TextStyle(color: context.subtle),
                    filled: false,
                    isDense: true,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 6),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    _IconAction(
                      icon: Icons.attach_file_rounded,
                      tooltip: '发送文件',
                      onTap: () =>
                          unawaited(_sendItems(app.gateway.pickFiles)),
                    ),
                    _IconAction(
                      icon: Icons.image_outlined,
                      tooltip: '发送图片',
                      onTap: () =>
                          unawaited(_sendItems(app.gateway.pickImages)),
                    ),
                    if (Platform.isWindows)
                      _IconAction(
                        icon: Icons.crop_rounded,
                        tooltip: '截图（${app.screenshotHotkeyLabel}）',
                        onTap: () => unawaited(_screenshot()),
                      ),
                    const Spacer(),
                    _SendButton(
                      active: canSend,
                      onTap: canSend ? () => unawaited(_sendText()) : null,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ChatHeader extends StatelessWidget {
  const _ChatHeader({
    required this.appState,
    required this.device,
    required this.onBack,
  });

  final AppState appState;
  final DiscoveredDevice device;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final back = onBack;
    final name = device.device.name;
    final original = appState.deviceStore.originalNameOf(device.device.id);
    Widget title = Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
          fontSize: 15.5, fontWeight: FontWeight.w700, color: context.ink),
    );
    // 设了备注时，悬停名字可以看到对方原来的名字（不再在界面上重复显示）。
    if (original != null && original != name) {
      title = Tooltip(message: original, child: title);
    }
    return Container(
      height: 62,
      padding: EdgeInsets.fromLTRB(back == null ? 24 : 10, 0, 14, 0),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.line)),
      ),
      child: Row(
        children: [
          if (back != null) ...[
            _IconAction(
                icon: Icons.arrow_back_rounded, tooltip: '返回', onTap: back),
            const SizedBox(width: 6),
          ],
          _AvatarWithPresence(
            appState: appState,
            device: device,
            size: 34,
            ringColor: context.canvas,
          ),
          const SizedBox(width: 12),
          Expanded(child: Align(alignment: Alignment.centerLeft, child: title)),
          Builder(
            builder: (buttonContext) => _IconAction(
              icon: Icons.more_horiz_rounded,
              tooltip: '更多',
              onTap: () {
                final box = buttonContext.findRenderObject();
                if (box is! RenderBox) return;
                unawaited(_deviceMenu(buttonContext, appState, device,
                    box.localToGlobal(Offset(0, box.size.height))));
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyChat extends StatelessWidget {
  const _EmptyChat({required this.appState, required this.device});

  final AppState appState;
  final DiscoveredDevice device;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Entrance(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _AvatarWithPresence(
              appState: appState,
              device: device,
              size: 72,
              ringColor: context.canvas,
            ),
            const SizedBox(height: 14),
            Text(device.device.name,
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: context.ink)),
            const SizedBox(height: 6),
            Text('发消息，或把文件拖进来',
                style: TextStyle(fontSize: 13, color: context.subtle)),
          ],
        ),
      ),
    );
  }
}

class _DateDivider extends StatelessWidget {
  const _DateDivider({required this.time});

  final DateTime time;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Row(
        children: [
          Expanded(child: Divider(height: 1, color: context.line)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(_dayLabel(time),
                style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: context.subtle)),
          ),
          Expanded(child: Divider(height: 1, color: context.line)),
        ],
      ),
    );
  }
}

/// 一条消息。收到的：不加气泡，正文直接铺开；自己发的：浅灰圆角块靠右。
/// 时间、复制、打开文件夹等操作平时隐藏，鼠标移上去才淡入。
class _MessageView extends StatefulWidget {
  const _MessageView({
    required this.appState,
    required this.message,
    required this.grouped,
  });

  final AppState appState;
  final ChatMessage message;
  final bool grouped;

  @override
  State<_MessageView> createState() => _MessageViewState();
}

class _MessageViewState extends State<_MessageView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _enter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 460),
    // 只给刚到的消息播放进场动画，翻历史时不闪。
    value: DateTime.now().difference(widget.message.timestamp).inSeconds.abs() < 4
        ? 0
        : 1,
  );
  bool _hover = false;
  bool _copied = false;
  Timer? _copiedTimer;

  ChatMessage get m => widget.message;

  @override
  void initState() {
    super.initState();
    if (_enter.value < 1) _enter.forward();
  }

  @override
  void dispose() {
    _enter.dispose();
    _copiedTimer?.cancel();
    super.dispose();
  }

  TransferRecord? get _record {
    final id = m.transferId;
    if (id == null) return null;
    for (final record in widget.appState.transferManager.records) {
      if (record.id == id) return record;
    }
    return null;
  }

  bool get _canCopy {
    if (m.kind == ChatKind.text) return (m.textContent ?? '').isNotEmpty;
    final path = m.filePath;
    return Platform.isWindows && path != null && File(path).existsSync();
  }

  Future<void> _copy() async {
    try {
      if (m.kind == ChatKind.text) {
        await Clipboard.setData(ClipboardData(text: m.textContent ?? ''));
      } else {
        await WindowPresenter.copyFilesToClipboard([m.filePath!]);
      }
      if (!mounted) return;
      setState(() => _copied = true);
      _copiedTimer?.cancel();
      _copiedTimer = Timer(const Duration(milliseconds: 1400), () {
        if (mounted) setState(() => _copied = false);
      });
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final sending = m.direction == ChatDirection.send;
    final record = _record;
    final body = sending ? _sentBody(record) : _receivedBody(record);
    final source = m.source;
    final path = m.filePath;
    final actions = AnimatedOpacity(
      opacity: _hover ? 1 : 0,
      duration: const Duration(milliseconds: 160),
      child: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_clock(m.timestamp),
                style: TextStyle(fontSize: 11, color: context.subtle)),
            if (source != null) ...[
              const SizedBox(width: 8),
              Icon(Icons.sync_rounded, size: 12, color: context.subtle),
              const SizedBox(width: 3),
              Text(source,
                  style: TextStyle(fontSize: 11, color: context.subtle)),
            ],
            const SizedBox(width: 4),
            if (_canCopy)
              _MiniAction(
                icon: _copied ? Icons.check_rounded : Icons.content_copy_rounded,
                tooltip: _copied ? '已复制' : '复制',
                onTap: () => unawaited(_copy()),
              ),
            if (m.kind != ChatKind.text && path != null && m.finalized)
              _MiniAction(
                icon: Icons.folder_open_rounded,
                tooltip: '在文件夹中显示',
                onTap: () => unawaited(openLocalFile(context, path)),
              ),
          ],
        ),
      ),
    );
    final fade = CurvedAnimation(parent: _enter, curve: _ease);
    final spring = CurvedAnimation(parent: _enter, curve: Curves.easeOutBack);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Padding(
        padding: EdgeInsets.only(top: widget.grouped ? 2 : 14),
        child: FadeTransition(
          opacity: fade,
          child: SlideTransition(
            position: Tween(
                    begin: Offset(sending ? 0.04 : -0.04, 0.12),
                    end: Offset.zero)
                .animate(fade),
            child: ScaleTransition(
              alignment:
                  sending ? Alignment.bottomRight : Alignment.bottomLeft,
              scale: Tween(begin: 0.94, end: 1.0).animate(spring),
              child: Column(
                crossAxisAlignment: sending
                    ? CrossAxisAlignment.end
                    : CrossAxisAlignment.start,
                children: [body, actions],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sentBody(TransferRecord? record) {
    if (m.kind == ChatKind.text) {
      return Container(
        constraints: const BoxConstraints(maxWidth: 560),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: context.chip,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SelectableText(
              m.textContent ?? m.fileName ?? '',
              style:
                  TextStyle(fontSize: 14.5, height: 1.55, color: context.ink),
            ),
            ..._status(record),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisSize: MainAxisSize.min,
      children: [_attachment(), ..._status(record)],
    );
  }

  Widget _receivedBody(TransferRecord? record) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (m.kind == ChatKind.text)
          SelectableText(
            m.textContent ?? m.fileName ?? '',
            style: TextStyle(fontSize: 14.5, height: 1.65, color: context.ink),
          )
        else
          _attachment(),
        ..._status(record),
      ],
    );
  }

  /// 只在需要注意时才显示状态：失败、取消、传输中。
  /// “已发送 / 已自动接收”这类常态不再写出来。
  List<Widget> _status(TransferRecord? record) {
    final error = record?.error ?? m.error;
    if (m.status == ChatStatus.failed || (error != null && !m.active)) {
      return [
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline_rounded,
                  size: 14, color: Colors.red.shade400),
              const SizedBox(width: 4),
              Flexible(
                child: Text(error ?? '发送失败',
                    style:
                        TextStyle(fontSize: 12, color: Colors.red.shade400)),
              ),
            ],
          ),
        ),
      ];
    }
    if (m.status == ChatStatus.cancelled) {
      return [
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('已取消',
              style: TextStyle(fontSize: 12, color: context.subtle)),
        ),
      ];
    }
    if (!m.active) return const [];
    if (record == null) {
      return [
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 10,
                height: 10,
                child: CircularProgressIndicator(
                    strokeWidth: 1.6, color: context.subtle),
              ),
              const SizedBox(width: 6),
              Text('等待发送',
                  style: TextStyle(fontSize: 12, color: context.subtle)),
            ],
          ),
        ),
      ];
    }
    final speed = widget.appState.transferManager.speedOf(record.id);
    final eta = speed == null
        ? null
        : formatEta(speed, record.size - record.bytesTransferred);
    return [
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: SizedBox(
          width: 240,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              TweenAnimationBuilder<double>(
                tween: Tween<double>(
                    end: record.progress.clamp(0.0, 1.0).toDouble()),
                duration: const Duration(milliseconds: 300),
                curve: _ease,
                builder: (context, value, _) => LinearProgressIndicator(
                  value: value,
                  minHeight: 4,
                  borderRadius: BorderRadius.circular(3),
                  backgroundColor: context.line,
                  valueColor: AlwaysStoppedAnimation(context.ink),
                ),
              ),
              if (speed != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '${formatBytes(speed)}/s${eta == null ? '' : ' · 剩余 $eta'}',
                    style: TextStyle(fontSize: 11, color: context.subtle),
                  ),
                ),
            ],
          ),
        ),
      ),
    ];
  }

  Widget _attachment() {
    final path = m.filePath;
    if (m.kind == ChatKind.image && path != null && File(path).existsSync()) {
      return _HoverLift(
        hover: _hover,
        child: GestureDetector(
          onTap: m.finalized ? () => unawaited(openLocalFile(context, path)) : null,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: ConstrainedBox(
                constraints:
                    const BoxConstraints(maxWidth: 320, maxHeight: 260),
                child: Image.file(
                  File(path),
                  fit: BoxFit.cover,
                  cacheWidth: 640,
                  gaplessPlayback: true,
                  errorBuilder: (context, error, stack) => _fileCard(),
                ),
              ),
            ),
          ),
        ),
      );
    }
    final canOpen = m.finalized && path != null && File(path).existsSync();
    return _HoverLift(
      hover: _hover,
      child: GestureDetector(
        onTap: canOpen ? () => unawaited(openLocalFile(context, path)) : null,
        child: _fileCard(),
      ),
    );
  }

  Widget _fileCard() {
    final isImage = m.kind == ChatKind.image;
    return Container(
      width: 300,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.line),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: context.chip,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(isImage ? Icons.image_outlined : _fileIcon(m.fileName),
                size: 21, color: context.ink),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  m.fileName ?? '文件',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: context.ink),
                ),
                const SizedBox(height: 3),
                Text(formatBytes(m.size),
                    style: TextStyle(fontSize: 11.5, color: context.subtle)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ───────────────────────── 小部件 ─────────────────────────

class _HoverLift extends StatelessWidget {
  const _HoverLift({required this.hover, required this.child});

  final bool hover;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedScale(
        scale: hover ? 1.015 : 1,
        duration: const Duration(milliseconds: 220),
        curve: _ease,
        child: child,
      );
}

class _IconAction extends StatefulWidget {
  const _IconAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  State<_IconAction> createState() => _IconActionState();
}

class _IconActionState extends State<_IconAction> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: Pressable(
          scale: 0.84,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: _hover && enabled
                  ? context.chipHover.withValues(alpha: 0.8)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(
              widget.icon,
              size: 20,
              color: !enabled
                  ? context.subtle.withValues(alpha: 0.4)
                  : (_hover ? context.ink : context.subtle),
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniAction extends StatelessWidget {
  const _MiniAction({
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
      waitDuration: const Duration(milliseconds: 300),
      child: Pressable(
        scale: 0.8,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            transitionBuilder: (child, animation) =>
                ScaleTransition(scale: animation, child: child),
            child: Icon(icon,
                key: ValueKey(icon), size: 14, color: context.subtle),
          ),
        ),
      ),
    );
  }
}

class _SendButton extends StatelessWidget {
  const _SendButton({required this.active, required this.onTap});

  final bool active;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      scale: 0.86,
      onTap: onTap,
      child: AnimatedScale(
        scale: active ? 1 : 0.88,
        duration: const Duration(milliseconds: 380),
        curve: Curves.easeOutBack,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 240),
          curve: _ease,
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: active ? context.accentFill : context.chip,
          ),
          child: Icon(Icons.arrow_upward_rounded,
              size: 20, color: active ? context.onAccent : context.subtle),
        ),
      ),
    );
  }
}

class _JumpButton extends StatelessWidget {
  const _JumpButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '回到最新',
      waitDuration: const Duration(milliseconds: 400),
      child: Pressable(
        scale: 0.86,
        onTap: onTap,
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: context.surface,
            shape: BoxShape.circle,
            border: Border.all(color: context.line),
            boxShadow: [
              BoxShadow(
                color: Colors.black
                    .withValues(alpha: context.isDark ? 0.5 : 0.10),
                blurRadius: 16,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Icon(Icons.arrow_downward_rounded,
              size: 18, color: context.ink),
        ),
      ),
    );
  }
}

class _DropOverlay extends StatelessWidget {
  const _DropOverlay({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: context.canvas.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
            color: context.ink.withValues(alpha: 0.25), width: 1.5),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.upload_file_rounded, size: 44, color: context.ink),
            const SizedBox(height: 12),
            Text('松开发送给 $name',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: context.ink)),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────── 工具函数 ─────────────────────────

IconData _deviceIcon(AppState app, DiscoveredDevice device) =>
    switch (device.device.platform) {
      'android' || 'ios' || 'mobile' => Icons.smartphone,
      'windows' || 'macos' || 'linux' => Icons.computer,
      _ => app.isDesktop ? Icons.smartphone : Icons.computer,
    };

IconData _fileIcon(String? name) {
  final lower = (name ?? '').toLowerCase();
  bool any(List<String> exts) => exts.any(lower.endsWith);
  if (any(['.zip', '.rar', '.7z', '.tar', '.gz'])) {
    return Icons.folder_zip_outlined;
  }
  if (any(['.mp4', '.mov', '.mkv', '.avi', '.webm'])) {
    return Icons.movie_outlined;
  }
  if (any(['.mp3', '.wav', '.flac', '.m4a', '.aac'])) {
    return Icons.audiotrack_outlined;
  }
  if (lower.endsWith('.pdf')) return Icons.picture_as_pdf_outlined;
  if (lower.endsWith('.apk')) return Icons.android;
  return Icons.insert_drive_file_outlined;
}

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String _two(int value) => value.toString().padLeft(2, '0');

String _clock(DateTime time) => '${_two(time.hour)}:${_two(time.minute)}';

String _dayLabel(DateTime time) {
  final now = DateTime.now();
  if (_sameDay(time, now)) return '今天';
  if (_sameDay(time, now.subtract(const Duration(days: 1)))) return '昨天';
  if (time.year == now.year) return '${time.month}月${time.day}日';
  return '${time.year}年${time.month}月${time.day}日';
}

String _shortTime(DateTime time) {
  final now = DateTime.now();
  if (_sameDay(time, now)) return _clock(time);
  if (_sameDay(time, now.subtract(const Duration(days: 1)))) return '昨天';
  return '${time.month}/${time.day}';
}

String _preview(ChatMessage message) => switch (message.kind) {
      ChatKind.text =>
        (message.textContent ?? message.fileName ?? '').replaceAll('\n', ' '),
      ChatKind.image => '[图片]',
      ChatKind.file => '[文件] ${message.fileName ?? ''}',
    };

Future<void> _deviceMenu(
  BuildContext context,
  AppState app,
  DiscoveredDevice device,
  Offset position,
) async {
  final overlay = Overlay.of(context).context.findRenderObject();
  if (overlay is! RenderBox) return;
  final value = await showMenu<String>(
    context: context,
    position: RelativeRect.fromRect(
      Rect.fromPoints(position, position),
      Offset.zero & overlay.size,
    ),
    items: const [
      PopupMenuItem(value: 'remark', child: Text('设置备注')),
      PopupMenuItem(value: 'remove', child: Text('删除设备')),
    ],
  );
  if (!context.mounted || value == null) return;
  final id = device.device.id;
  if (value == 'remark') {
    final controller =
        TextEditingController(text: app.deviceStore.remarkOf(id) ?? '');
    final remark = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('设置备注'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
              hintText: app.deviceStore.originalNameOf(id) ?? ''),
          onSubmitted: (text) => Navigator.pop(dialogContext, text),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (remark != null) await app.setRemark(id, remark);
    return;
  }
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('删除「${device.device.name}」？'),
      content: const Text('删除后需要重新配对才能互传。'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('删除'),
        ),
      ],
    ),
  );
  if (confirmed == true) await app.removeDevice(id);
}
