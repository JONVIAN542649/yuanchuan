import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import '../services/netdisk/common.dart' show parseShareLink;
import 'package:flutter/gestures.dart'
    show
        GestureDisposition,
        GestureMultiDragStartCallback,
        MultiDragGestureRecognizer,
        MultiDragPointerState,
        PointerDeviceKind,
        PointerDownEvent,
        kPrimaryButton;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat_models.dart';
import '../models/transfer_models.dart';
import '../reminders/page.dart';
import '../services/app_state.dart';
import '../services/chat_store.dart';
import '../services/composite_clipboard.dart';
import '../services/plugin_registry.dart';
import '../services/speed_monitor.dart';
import '../services/update_service.dart';
import '../services/tray_service.dart';
import '../services/window_presenter.dart';
import '../theme/app_theme.dart';
import '../theme/app_motion.dart';
import 'ai_assistant_page.dart';
import 'devices_page.dart' show ChatMoreButton, showPairingDialog, firewallBanner;
import 'image_viewer.dart';
import 'media_util.dart';
import 'phone_recent_dialog.dart';
import 'netdisk_page.dart';
import 'plugin_manager_page.dart';
import 'schedule_page.dart';
import 'settings_page.dart';
import 'update_page.dart';
import 'window_mode_menu.dart';
import '../theme/smooth_scroll.dart';

// 电脑端主界面（0.6 重做）。
//
// 结构：左侧窄栏（置顶 / 窗口形态 / 消息 / 设置 / 本机头像）
//      + 会话列表（设备即会话，显示最后一条消息）
//      + 聊天区（参考 Claude：收到的消息不加气泡，自己发的是浅灰圆角块）。
// 窗口窄于 780 时退化为单栏：列表 ⇄ 聊天。
// 手机端仍走原来的 HomePage，不受影响。

const _ease = Curves.easeOutCubic;

enum _Pane { chats, favorites, ai, downloads, remote, plugins, settings }

/// 聊天里点“用网盘下载”时，切到下载页并填好链接。
void Function(String text)? openNetdiskLink;

class DesktopShell extends StatefulWidget {
  const DesktopShell({required this.appState, super.key});

  final AppState appState;

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  _Pane _pane = _Pane.chats;
  String? _netdiskLink;
  int _netdiskSeed = 0;
  String? _selectedId;
  bool _autoPicked = false;

  /// 当前打开的插件 id；null 且 _pane == plugins 时显示插件管理面板。
  String? _pluginViewId;

  void _openPlugin(String id) {
    setState(() {
      _pane = _Pane.plugins;
      _pluginViewId = id;
    });
    unawaited(_savePaneState());
  }

  void _closePluginView() {
    setState(() => _pluginViewId = null);
    unawaited(_savePaneState());
  }

  /// 记住离开时的面板与打开的插件，回来 / 重启后原样恢复（14 状态记忆）。
  static const _paneKey = 'local_file_drop.desktop.pane';
  static const _pluginViewKey = 'local_file_drop.desktop.plugin_view';

  Future<void> _loadPaneState() async {
    final preferences = await SharedPreferences.getInstance();
    final paneName = preferences.getString(_paneKey);
    final pluginId = preferences.getString(_pluginViewKey);
    if (!mounted || paneName == null) return;
    for (final pane in _Pane.values) {
      if (pane.name == paneName) {
        setState(() {
          _pane = pane;
          _pluginViewId =
              (pluginId != null && pluginId.isNotEmpty) ? pluginId : null;
        });
        return;
      }
    }
  }

  Future<void> _savePaneState() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_paneKey, _pane.name);
    await preferences.setString(_pluginViewKey, _pluginViewId ?? '');
  }

  /// 会话列表宽度：可拖动调节；拖到阈值以下收成一列头像。
  static const _listMin = 220.0;
  static const _listMax = 420.0;
  static const _listCollapsed = 0.0;
  static const _collapseAt = 160.0;
  double _listWidth = 300;
  double _dragWidth = 300;
  bool _resizing = false;
  bool get _collapsed => _listWidth <= _listCollapsed;

  Future<void> _loadListWidth() async {
    final preferences = await SharedPreferences.getInstance();
    final saved = preferences.getDouble('local_file_drop.desktop.list_width');
    if (saved != null && mounted) setState(() => _listWidth = _dragWidth = saved);
  }

  void _onResize(double dx) {
    _dragWidth = (_dragWidth + dx).clamp(0.0, _listMax);
    // 拖动时实时跟手；小于阈值就“吸”成头像列，大于就至少是最小宽度。
    final next = _dragWidth < _collapseAt
        ? _listCollapsed
        : _dragWidth.clamp(_listMin, _listMax);
    if (next != _listWidth) setState(() => _listWidth = next);
  }

  Future<void> _endResize() async {
    setState(() {
      _resizing = false;
      _dragWidth = _listWidth;
    });
    final preferences = await SharedPreferences.getInstance();
    await preferences.setDouble('local_file_drop.desktop.list_width', _listWidth);
  }

  AppState get app => widget.appState;
  Future<void> _openUpdate() async {
    final release = app.desktopUpdate;
    if (release == null) return;
    final skipped = await showMotionDialog<bool>(
      context: context,
      builder: (_) => UpdateDialog(
        release: release,
        beforeInstall: app.flushPending,
        startImmediately: true,
      ),
    );
    if (skipped == true && mounted) app.dismissDesktopUpdate(release);
  }

  @override
  void initState() {
    super.initState();
    openNetdiskLink = (text) {
      if (!mounted) return;
      setState(() {
        _netdiskLink = text;
        _netdiskSeed++;
        _pane = _Pane.downloads;
      });
      unawaited(_savePaneState());
    };
    unawaited(_loadListWidth());
    unawaited(_loadPaneState());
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
        showMotionDialog<void>(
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

  }

  @override
  void dispose() {
    openNetdiskLink = null;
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

  void _open(String id) {
    widget.appState.probeDevice(id);
    setState(() {
      _selectedId = id;
      _pane = _Pane.chats;
    });
    unawaited(_savePaneState());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.canvas,
      body: LayoutBuilder(builder: (context, constraints) {
        // 列表能收成头像列了，窄窗口也用左右两栏；只有很窄时才单栏切换。
        final narrow = constraints.maxWidth < 520;
        if (!narrow && constraints.maxWidth < 780 && !_collapsed &&
            !_resizing && _listWidth > _listCollapsed) {
          // 窗口不够宽：自动收成头像列，不挤聊天区。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_collapsed) {
              setState(() => _listWidth = _dragWidth = _listCollapsed);
            }
          });
        }
        _autoPick(narrow);
        final selected = _find(_selectedId);
        final Widget content;
        if (_pane == _Pane.settings) {
          content = KeyedSubtree(
            key: const ValueKey('settings'),
            child: _SettingsPane(appState: app),
          );
        } else if (_pane == _Pane.ai) {
          content = KeyedSubtree(
            key: const ValueKey('ai-assistant'),
            child: AiAssistantPage(appState: app, embedded: true),
          );
        } else if (_pane == _Pane.remote) {
          content = KeyedSubtree(
            key: const ValueKey('remote'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const _PaneHeader(title: '远程桌面'),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 780),
                        child: RemoteDesktopPanel(appState: app),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        } else if (_pane == _Pane.plugins) {
          // 插件面板：_pluginViewId 为空时是管理页（添加 / 排序 / 移进更多），
          // 非空时直接打开该插件本身。插件入口只在左栏，不进系统托盘。
          final activePlugin = _pluginViewId;
          content = KeyedSubtree(
            key: ValueKey('plugins-${activePlugin ?? 'manage'}'),
            child: activePlugin == null
                ? _PluginsPane(appState: app, onOpenPlugin: _openPlugin)
                : _PluginHost(
                    appState: app,
                    pluginId: activePlugin,
                    onBack: _closePluginView,
                  ),
          );
        } else if (_pane == _Pane.downloads) {
          content = KeyedSubtree(
            key: ValueKey('downloads-$_netdiskSeed'),
            child: NetdiskPage(initialLink: _netdiskLink),
          );
        } else if (_pane == _Pane.favorites) {
          content = KeyedSubtree(
            key: const ValueKey('favorites'),
            child: _FavoritesPane(appState: app, onJump: _open),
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
                AnimatedContainer(
                  // 拖动时不加动画（跟手）；松手吸附 / 收起时才有过渡。
                  duration: _resizing
                      ? Duration.zero
                      : motionDurationOf(context),
                  curve: motionCurveOf(context),
                  width: _listWidth,
                  // 收起时列表宽度缩到 0，内容保持原宽被裁掉（不会挤成一团）；
                  // 头像同时出现在最左边的栏里。
                  child: ClipRect(
                    child: OverflowBox(
                      alignment: Alignment.centerLeft,
                      minWidth: 220,
                      maxWidth: _listWidth < 220 ? 220 : _listWidth,
                      child: _ConversationList(
                        appState: app,
                        selectedId: selected?.device.id,
                        onOpen: _open,
                      ),
                    ),
                  ),
                ),
                // 拖动条：按住左右拖可调列表宽度，双击在“展开 / 收起”之间切换。
                MouseRegion(
                  cursor: SystemMouseCursors.resizeColumn,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragStart: (_) => setState(() {
                      _resizing = true;
                      _dragWidth = _listWidth;
                    }),
                    onHorizontalDragUpdate: (d) => _onResize(d.delta.dx),
                    onHorizontalDragEnd: (_) => unawaited(_endResize()),
                    onDoubleTap: () {
                      setState(() => _listWidth = _dragWidth =
                          _collapsed ? 300 : _listCollapsed);
                      unawaited(_endResize());
                    },
                    child: SizedBox(
                      width: 8,
                      child: Center(
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          width: _resizing ? 3 : 0,
                          height: 48,
                          decoration: BoxDecoration(
                            color: context.accent.withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(0, 0, 8, 8),
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
color:context.canvas,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                          color: context.line.withValues(alpha: 0.6)),
                    ),
                    child: SequentialPaneSwitcher(
                      child: selected == null
                          ? const _NoSelection(key: ValueKey('none'))
                          : DesktopChat(
                              key: ValueKey(selected.device.id),
                              appState: app,
                              device: selected,
                            ),
                    ),
                  ),
                ),
              ],
            ),
          );
        }
        return Column(
          children: [
            _CaptionBar(
              appState: app,
              onUpdate: _openUpdate,
            ),
            Expanded(
              child: Row(
          children: [
            _Rail(
              appState: app,
              pane: _pane,
              unread: app.chatStore.devicesWithUnread.isNotEmpty,
              activePluginId: _pane == _Pane.plugins ? _pluginViewId : null,
              onOpenPlugin: _openPlugin,
              onSelect: (pane) {
                setState(() {
                  if (pane == _Pane.downloads && _pane != _Pane.downloads) {
                    _netdiskLink = null;
                  }
                  _pane = pane;
                  // 点左栏「插件」按钮（而不是某个插件）时回到管理面板。
                  if (pane == _Pane.plugins) _pluginViewId = null;
                });
                unawaited(_savePaneState());
              },
              collapsedChats: !narrow && _pane == _Pane.chats && _collapsed
                  ? Column(
                      children: [
                        for (final device in app.devices)
                          _CompactConversation(
                            appState: app,
                            device: device,
                            selected: device.device.id == selected?.device.id,
                            onTap: () => _open(device.device.id),
                          ),
                        const SizedBox(height: 4),
                        _IconAction(
                          icon: Icons.add_rounded,
                          tooltip: '配对新设备',
                          onTap: () =>
                              unawaited(showPairingDialog(context, app)),
                        ),
                      ],
                    )
                  : null,
            ),
            Expanded(
              child: SequentialPaneSwitcher(child: content),
            ),
          ],
              ),
            ),
          ],
        );
      }),
    );
  }
}

/// 自绘标题栏：和界面同一个底色，没有分隔线，像 Claude 一样融为一体。
/// 空白处拖动窗口、双击最大化；右边是最小化 / 最大化 / 关闭（关闭 = 收进托盘）。
class _CaptionBar extends StatefulWidget {
  const _CaptionBar({
    required this.appState,
    required this.onUpdate,
  });

  final AppState appState;
  final VoidCallback onUpdate;

  @override
  State<_CaptionBar> createState() => _CaptionBarState();
}

class _CaptionBarState extends State<_CaptionBar> {
  @override
  void initState() {
    super.initState();
    WindowPresenter.maximizedNotifier.addListener(_onMaxChanged);
  }

  @override
  void dispose() {
    WindowPresenter.maximizedNotifier.removeListener(_onMaxChanged);
    super.dispose();
  }

  void _onMaxChanged() {
    if (mounted) setState(() {});
  }

  bool get _maximized => WindowPresenter.maximizedNotifier.value;

  Future<void> _toggleMax() => WindowPresenter.toggleMaximize();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 34,
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => unawaited(WindowPresenter.startDragging()),
              onDoubleTap: () => unawaited(_toggleMax()),
              child: Padding(
                padding: const EdgeInsets.only(left: 16),
                child: Row(
                  children: [
                    const BrandMark(size: 16),
                    const SizedBox(width: 8),
                    Text('原传',
                        style: TextStyle(
                            fontFamily: context.titleFont,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: context.subtle)),
                  ],
                ),
              ),
            ),
          ),
          ListenableBuilder(
            listenable: widget.appState,
            builder: (context, _) => DesktopUpdateButton(
              release: widget.appState.desktopUpdate,
              onPressed: widget.onUpdate,
            ),
          ),
          AnimatedBuilder(
            animation: widget.appState,
            builder: (context, _) {
              final pinned = widget.appState.desktopPinned;
              return _CaptionButton(
                icon: Icons.push_pin_outlined,
                iconSize: 15,
                active: pinned,
                tooltip: pinned ? '取消置顶' : '窗口置顶',
                onTap: () => unawaited(widget.appState.toggleDesktopPinned()),
              );
            },
          ),
          Builder(
            builder: (buttonContext) => _CaptionButton(
              icon: Icons.picture_in_picture_alt_outlined,
              iconSize: 15,
              tooltip: '切换窗口形态',
              onTap: () {
                final box = buttonContext.findRenderObject();
                if (box is! RenderBox) return;
                unawaited(showWindowMenuAt(
                  buttonContext,
                  widget.appState,
                  box.localToGlobal(Offset(0, box.size.height)),
                ));
              },
            ),
          ),
          _CaptionButton(
            icon: Icons.remove_rounded,
            tooltip: '最小化',
            onTap: () => unawaited(WindowPresenter.minimize()),
          ),
          _CaptionButton(
            icon: _maximized
                ? Icons.filter_none_rounded
                : Icons.crop_square_rounded,
            iconSize: _maximized ? 13 : 15,
            tooltip: _maximized ? '还原' : '最大化',
            onTap: () => unawaited(_toggleMax()),
          ),
          _CaptionButton(
            icon: Icons.close_rounded,
            tooltip: '关闭（收进托盘）',
            danger: true,
            onTap: () => unawaited(WindowPresenter.closeWindow()),
          ),
        ],
      ),
    );
  }
}

class _CaptionButton extends StatefulWidget {
  const _CaptionButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.danger = false,
    this.active = false,
    this.iconSize = 16,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool danger;
  final bool active;
  final double iconSize;

  @override
  State<_CaptionButton> createState() => _CaptionButtonState();
}

class _CaptionButtonState extends State<_CaptionButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final hoverColor = widget.danger
        ? const Color(0xFFE81123)
        : context.ink.withValues(alpha: context.isDark ? 0.08 : 0.06);
    final idleColor = !widget.danger && widget.active
        ? context.accent.withValues(alpha: 0.12)
        : Colors.transparent;
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 600),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 46,
            height: 34,
            color: _hover ? hoverColor : idleColor,
            child: Icon(widget.icon,
                size: widget.iconSize,
                color: _hover && widget.danger
                    ? Colors.white
                    : (widget.active && !widget.danger
                        ? context.accent
                        : context.subtle)),
          ),
        ),
      ),
    );
  }
}

// ───────────────────────── 左侧窄栏 ─────────────────────────

class _Rail extends StatefulWidget {
  const _Rail({
    required this.appState,
    required this.pane,
    required this.unread,
    required this.onSelect,
    required this.onOpenPlugin,
    this.activePluginId,
    this.collapsedChats,
  });

  final AppState appState;
  final _Pane pane;
  final bool unread;
  final ValueChanged<_Pane> onSelect;
  final ValueChanged<String> onOpenPlugin;

  /// 当前打开的插件 id（仅当 pane == plugins 时有效）。
  final String? activePluginId;

  /// 会话列表收起后，头像和“＋”并进这一栏。
  final Widget? collapsedChats;

  @override
  State<_Rail> createState() => _RailState();
}

class _RailState extends State<_Rail> {
  final _railScroll=ScrollController();
  @override
  void dispose(){
    _railScroll.dispose();
    super.dispose();
  }

  static const _orderKey = 'local_file_drop.desktop.rail_order.v1';
  static const _defaultOrder = <String>[
    'chats',
    'ai',
    'downloads',
    'remote',
  ];

  List<String> _order = List<String>.of(_defaultOrder);

  @override
  void initState() {
    super.initState();
    unawaited(_loadOrder());
  }

  Future<void> _loadOrder() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getStringList(_orderKey);
    if (saved == null || !mounted) return;
    final next = <String>[
      for (final id in saved)
        if (_defaultOrder.contains(id) || id.startsWith('plugin:')) id,
      for (final id in _defaultOrder)
        if (!saved.contains(id)) id,
    ];
    setState(() => _order = next);
  }

  Future<void> _saveOrder() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_orderKey, _order);
  }

  void _onReorderRail(String dragged, String target) {
    if (dragged == target) return;
    for (final plugin in widget.appState.pluginRegistry.visiblePlugins) {
      final key = 'plugin:${plugin.id}';
      if (!_order.contains(key)) _order.add(key);
    }
    final from = _order.indexOf(dragged);
    final to = _order.indexOf(target);
    if (from >= 0 && to >= 0) {
      setState(() => _order.insert(to, _order.removeAt(from)));
      unawaited(_saveOrder());
    }
  }

  Widget _wrapDraggable(String dragKey, Widget child) {
    final feedback = Material(
      color: Colors.transparent,
      child: Opacity(opacity: 0.85, child: child),
    );
    final childWhenDragging = Opacity(opacity: 0.3, child: child);
    return DragTarget<String>(
      onWillAcceptWithDetails: (d) =>
          d.data != dragKey && (_order.contains(d.data) || d.data.startsWith('plugin:')),
      onAcceptWithDetails: (d) => _onReorderRail(d.data, dragKey),
      builder: (context, candidateData, _) {
        final hovered = candidateData.isNotEmpty;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          decoration: hovered
              ? BoxDecoration(
                  border: Border(
                    top: BorderSide(color: context.accent, width: 2),
                  ),
                )
              : null,
          child: LongPressDraggable<String>(
            data: dragKey,
            axis: Axis.vertical,
            delay: const Duration(milliseconds: 350),
            feedback: feedback,
            childWhenDragging: childWhenDragging,
            // 鼠标按住拖动超过 6px 才启动（不动/≤6px 微抖动/350ms 长按都由
            // LongPressDraggable 处理），避免立即拖拽吞掉普通点击。
            child: _RailMouseDraggable(
              data: dragKey,
              axis: Axis.vertical,
              feedback: feedback,
              childWhenDragging: childWhenDragging,
              child: child,
            ),
          ),
        );
      },
    );
  }

  Widget _buildNavButton(BuildContext context, String id) {
    return switch (id) {
      'chats' => _RailButton(
          icon: Icons.chat_bubble_outline_rounded,
          tooltip: '消息',
          selected: widget.pane == _Pane.chats,
          badge: widget.unread,
          onTap: () => widget.onSelect(_Pane.chats),
        ),
      'ai' => _RailButton(
          icon: Icons.auto_awesome_outlined,
          tooltip: widget.appState.anyConfig.assistantName,
          selected: widget.pane == _Pane.ai,
          onTap: () => widget.onSelect(_Pane.ai),
        ),
      // 收藏夹已固定在底部「···」与「设置」之间；网盘下载/远程桌面已插件化。
      _ => const SizedBox.shrink(),
    };
  }

  @override
  Widget build(BuildContext context) {
    // 插件列表随注册表变化（添加 / 隐藏 / 排序）即时刷新左栏。
    return ListenableBuilder(
      listenable: widget.appState.pluginRegistry,
      builder: (context, _) => _buildRail(context),
    );
  }

  Widget _buildRail(BuildContext context) {
    final isWin = Theme.of(context).platform == TargetPlatform.windows;
    final registry = widget.appState.pluginRegistry;
    final visiblePlugins = registry.visiblePlugins;

    final plugins = {if(isWin) for(final p in visiblePlugins) 'plugin:${p.id}':p};
    final navIds = <String>{
      for(final id in _order)
        if (id.startsWith('plugin:') ? plugins.containsKey(id) :
            (id != 'downloads' && id != 'remote' && (isWin || ['chats','ai'].contains(id)))) id,
      ...plugins.keys
    };
    return Container(
      width: 64,
      // Claude 的侧栏比内容区稍深一点，靠底色区分层次，不用重边框。
color:context.isDark?const Color(0xff1f1f1f):const Color(0xfffafafa),
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        children: [
          // 导航、插件、收起的会话列表统一放进可滚动区：条目再多也能滑。
          Expanded(
            child: RawScrollbar(controller:_railScroll,scrollbarOrientation:ScrollbarOrientation.right,thickness:3,radius:const Radius.circular(3),thumbColor:context.subtle.withValues(alpha:.32),child:ScrollConfiguration(behavior:ScrollConfiguration.of(context).copyWith(scrollbars:false),child:SingleChildScrollView(controller:_railScroll,
              child: Column(
                children: [
                  for (final id in navIds) ...[
                    const SizedBox(height: 4),
                    if (plugins[id] case final plugin?)
                      _wrapDraggable(id, _RailButton(
                        icon: _pluginRailIcon(plugin.id),
                        tooltip:plugin.name,
                        selected:widget.pane==_Pane.plugins && widget.activePluginId==plugin.id,
                        onTap:()=>widget.onOpenPlugin(plugin.id),
                      ))
                    else _wrapDraggable(id,_buildNavButton(context,id)),
                  ],
                  if (widget.collapsedChats != null) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: SizedBox(
                        width: 28,
                        child: Divider(
                            height: 1,
                            thickness: 1,
                            color: context.line),
                      ),
                    ),
                    widget.collapsedChats!,
                  ],
                ],
              ),
            ))),
          ),
          if (isWin) ...[
            _RailButton(
              icon: Icons.more_horiz,
              tooltip: '更多',
              selected:
                  widget.pane == _Pane.plugins && widget.activePluginId == null,
              onTap: () => widget.onSelect(_Pane.plugins),
            ),
            const SizedBox(height: 4),
          ],
          _RailButton(
            icon: Icons.bookmarks_outlined,
            tooltip: '收藏夹',
            selected: widget.pane == _Pane.favorites,
            onTap: () => widget.onSelect(_Pane.favorites),
          ),
          const SizedBox(height: 4),
          _RailButton(
            icon: Icons.tune_outlined,
            tooltip: '设置',
            selected: widget.pane == _Pane.settings,
            onTap: () => widget.onSelect(_Pane.settings),
          ),
          const SizedBox(height: 10),
          Tooltip(
            message:
                '${widget.appState.identityService.identity.name}（点击修改个人资料）',
            waitDuration: const Duration(milliseconds: 400),
            child: Pressable(
              scale: 0.88,
              onTap: () => showProfileDialog(context, widget.appState),
              child: DeviceAvatar(
                size: 34,
                icon: Icons.computer,
                bytes: widget.appState.selfAvatarBytes,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 左栏鼠标专用拖拽：只有鼠标指针移动超过 [threshold] 才启动，触摸指针完全忽略
/// （触摸/长按排序仍由外层 [LongPressDraggable] 的 350ms 延迟负责）。
class _RailMouseDraggable extends Draggable<String> {
  const _RailMouseDraggable({
    required super.child,
    required super.feedback,
    super.data,
    super.axis,
    super.childWhenDragging,
  });

  @override
  MultiDragGestureRecognizer createRecognizer(
      GestureMultiDragStartCallback onStart) {
    return _RailMouseDragRecognizer()..onStart = onStart;
  }
}

class _RailMouseDragRecognizer extends MultiDragGestureRecognizer {
  _RailMouseDragRecognizer({super.debugOwner});

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.mouse) return;
    super.addAllowedPointer(event);
  }

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) {
    return _RailMouseDragState(event.position, event.kind, gestureSettings);
  }

  @override
  String get debugDescription => 'rail mouse multidrag';
}

class _RailMouseDragState extends MultiDragPointerState {
  _RailMouseDragState(super.initialPosition, super.kind, super.gestureSettings);

  /// 鼠标移动超过 10px 才启动拖拽，保证 ≤10px 微抖动由 Pressable 稳定触发点击。
  static const double threshold = 10.0;

  @override
  void checkForResolutionAfterMove() {
    assert(pendingDelta != null);
    if (pendingDelta!.distance > threshold) {
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) {
    starter(initialPosition);
  }
}

class _RailButton extends StatefulWidget {
  const _RailButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.selected = false,
    this.badge = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool selected;
  final bool badge;

  @override
  State<_RailButton> createState() => _RailButtonState();
}

class _RailButtonState extends State<_RailButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final on = widget.selected;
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
                        color: context.accent,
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
                      widget.icon,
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

// ───────────────────────── 插件（左栏入口 + 面板） ─────────────────────────

IconData _pluginRailIcon(String id) => switch(id) {
 'reminders'||'ai_reminders'=>Icons.notifications_none_outlined,
 'schedule'=>Icons.calendar_today_outlined,
 'downloads'=>Icons.cloud_download_outlined,
 'remote'=>Icons.desktop_windows_outlined,
 _=>Icons.widgets_outlined,
};

/// 左栏「插件」面板：插件管理列表（添加 / 排序 / 移进更多 / 移除）。
class _PluginsPane extends StatelessWidget {
  const _PluginsPane({required this.appState, required this.onOpenPlugin});

  final AppState appState;
  final ValueChanged<String> onOpenPlugin;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _PaneHeader(title: '插件'),
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: PluginManagerList(
                appState: appState,
                desktop: true,
                onOpenPlugin: onOpenPlugin,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 打开某个插件本身。
class _PluginHost extends StatelessWidget {
  const _PluginHost({
    required this.appState,
    required this.pluginId,
    required this.onBack,
  });

  final AppState appState;
  final String pluginId;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    if (pluginId == 'reminders' || pluginId == 'ai_reminders') {
      return ReminderPage(
        onBack: onBack,
        store: appState.aiReminderStore,
      );
    }
    if (pluginId == 'downloads') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _PaneHeader(title: '网盘下载', trailing: [
            IconButton(
              tooltip: '返回插件管理',
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back_rounded, size: 19),
            ),
          ]),
          const Expanded(child: NetdiskPage()),
        ],
      );
    }
    if (pluginId == 'remote') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _PaneHeader(title: '远程桌面', trailing: [
            IconButton(
              tooltip: '返回插件管理',
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back_rounded, size: 19),
            ),
          ]),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 780),
                  child: RemoteDesktopPanel(appState: appState),
                ),
              ),
            ),
          ),
        ],
      );
    }
    if (pluginId == 'schedule') {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 860),
          child: SchedulePage(
            appState: appState,
            embedded: true,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PaneHeader(title: pluginById(pluginId)?.name ?? '插件', trailing: [
          IconButton(
            tooltip: '返回插件管理',
            onPressed: onBack,
            icon: const Icon(Icons.arrow_back_rounded, size: 19),
          ),
        ]),
        Expanded(
          child: Center(
            child: Text('这个插件没有可显示的界面',
                style: TextStyle(fontSize: 13.5, color: context.subtle)),
          ),
        ),
      ],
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
              fontFamily: context.titleFont,
              fontSize: 21,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.2,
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

class _CompactConversation extends StatelessWidget {
  const _CompactConversation({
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
  Widget build(BuildContext context) {
    final unread =
        appState.chatStore.devicesWithUnread.contains(device.device.id);
    return Tooltip(
      message: device.device.name,
      waitDuration: const Duration(milliseconds: 300),
      preferBelow: false,
      child: Pressable(
        scale: 0.9,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: selected ? context.chip : Colors.transparent,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  _AvatarWithPresence(
                    appState: appState,
                    device: device,
                    size: 44,
                    ringColor: selected ? context.chip : context.canvas,
                  ),
                  if (unread)
                    Positioned(
                      top: -1,
                      right: -1,
                      child: Container(
                        width: 11,
                        height: 11,
                        decoration: BoxDecoration(
                          color: const Color(0xFFE5484D),
                          shape: BoxShape.circle,
                          border: Border.all(color: context.canvas, width: 2),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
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
                              fontWeight: FontWeight.w600,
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
//
// 参考微信：顶部只有对方名字（居中）；每条消息下面一行小字：时间 · 复制 · 备注。
// 收到的消息不加气泡，自己发的是浅灰圆角块；文字不缩小。
// 收到还没打开过的文件，左边有一条醒目的竖线 + “未查看”。
// 按住左键在空白处拖动 = 框选多条消息，Ctrl+C 或底部按钮一次复制。

class DesktopChat extends StatefulWidget {
  const DesktopChat({
    required this.appState,
    required this.device,
    this.onBack,
    this.compact = false,
    super.key,
  });

  final AppState appState;
  final DiscoveredDevice device;
  final VoidCallback? onBack;

  /// 悬浮小窗：不显示顶部名字栏（小窗自己有），边距更紧凑。
  final bool compact;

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
    // Ctrl+V：剪贴板里是图片 / 文件就直接发；是文字就照常粘贴进输入框。
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.keyV &&
        HardwareKeyboard.instance.isControlPressed) {
      unawaited(_pasteMedia());
    }
    return KeyEventResult.ignored;
  });

  bool _pasting = false;

  Future<void> _pasteMedia() async {
    if (_pasting || !Platform.isWindows) return;
    _pasting = true;
    try {
      final paths = await WindowPresenter.readClipboardFiles();
      if (paths.isEmpty) return;
      await _sendItems(() => app.gateway.itemsFromPaths(paths));
    } catch (error) {
      _toast('粘贴失败：$error');
    } finally {
      _pasting = false;
    }
  }
  final _listFocus = FocusNode();
  final _scroll = SmoothScrollController();
  bool _dragging = false;
  bool _showJump = false;
  bool _focused = false;

  // 框选多选
  final Map<String, GlobalKey> _itemKeys = {};
  final Map<String, GlobalKey> _contentKeys = {};
  final Set<String> _selected = {};
  final _listKey = GlobalKey();
  Set<String> _beforeBox = const {};
  Offset? _boxStart;
  Offset? _boxEnd;
  double _boxStartScrollOffset = 0;
  Timer? _autoScrollTimer;

  AppState get app => widget.appState;
  String get _id => widget.device.device.id;
  String get _draftKey => 'peer:$_id';
  StreamSubscription<String>? _jumpSub;
  String? _flashId;

  void _restoreDraft() {
    final text = app.draftStore.read(_draftKey);
    _input.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  /// 待处理列表里点了某条：滚到它的位置，闪一下提示。
  Future<void> _jumpTo(String messageId) async {
    final messages = app.chatStore.messagesOf(_id);
    final index = messages.indexWhere((m) => m.id == messageId);
    if (index < 0 || !_scroll.hasClients) return;
    setState(() => _flashId = messageId);
    // 倒序列表：从底部往上第 n 条。先估算位置跳过去，让它被建出来，再精确对齐。
    final fromBottom = messages.length - 1 - index;
    final estimate = (fromBottom * 90.0)
        .clamp(0.0, _scroll.position.maxScrollExtent);
    await _scroll.animateTo(estimate,
        duration: const Duration(milliseconds: 360), curve: _ease);
    final target = _itemKeys[messageId]?.currentContext;
    if (target != null && target.mounted) {
      await Scrollable.ensureVisible(target,
          alignment: 0.4,
          duration: const Duration(milliseconds: 320),
          curve: _ease);
    }
    Timer(const Duration(milliseconds: 1600), () {
      if (mounted && _flashId == messageId) setState(() => _flashId = null);
    });
  }

  @override
  void initState() {
    super.initState();
    _jumpSub = _jumpRequests.stream.listen((id) => unawaited(_jumpTo(id)));
    app.chatStore.addListener(_onStore);
    _restoreDraft();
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
  void didUpdateWidget(covariant DesktopChat oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device.device.id != widget.device.device.id) {
      _pendingToggle = null;
      _selected.clear();
      _boxStart = _boxEnd = null;
      _restoreDraft();
    }
  }

  @override
  void dispose() {
    _autoScrollTimer?.cancel();
    _jumpSub?.cancel();
    app.chatStore.removeListener(_onStore);
    unawaited(app.draftStore.flush());
    _scroll.dispose();
    _input.dispose();
    _focus.dispose();
    _listFocus.dispose();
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
    if (_boxStart != null) _updateBoxSelection();
  }

  /// 列表倒序（reverse），offset 0 就是最新消息：打开即在最底部。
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
    app.draftStore.clear(_draftKey);
    setState(() {});
    try {
      final sending=app.chatStore.sendText(widget.device, text);
      WidgetsBinding.instance.addPostFrameCallback((_){if(mounted)_toBottom();});
      await sending;
    } catch (error) {
      _toast('$error');
    }
  }

  Future<void> _sendItems(Future<List<TransferItem>> Function() pick) async {
    try {
      final items = await pick();
      if (items.isEmpty) return;
      final sending=app.chatStore.sendFiles(widget.device, items);
      WidgetsBinding.instance.addPostFrameCallback((_){if(mounted)_toBottom();});
      await sending;
    } catch (error) {
      _toast('$error');
    }
  }

  // ───── 框选 ─────

  bool get _selecting => _selected.isNotEmpty || _boxStart != null;

  Offset? _effectiveBoxStart() {
    final start = _boxStart;
    if (start == null) return null;
    final currentOffset = _scroll.hasClients ? _scroll.offset : 0.0;
    return Offset(
      start.dx,
      marqueeEffectiveStartY(start.dy, _boxStartScrollOffset, currentOffset),
    );
  }

  void _updateBoxSelection() {
    final start = _effectiveBoxStart();
    final end = _boxEnd;
    if (start == null || end == null) return;
    final box = _listKey.currentContext?.findRenderObject();
    if (box is! RenderBox) return;
    final rect = Rect.fromPoints(start, end);
    final next = {..._beforeBox};
    _itemKeys.forEach((id, key) {
      final render = key.currentContext?.findRenderObject();
      if (render is! RenderBox || !render.attached) return;
      final itemRect =
          render.localToGlobal(Offset.zero, ancestor: box) & render.size;
      if (itemRect.overlaps(rect)) next.add(id);
    });
    setState(() {
      _selected
        ..clear()
        ..addAll(next);
    });
  }

  void _tickAutoScroll(Timer timer) {
    if (!mounted || _boxStart == null || _boxEnd == null || !_scroll.hasClients) {
      timer.cancel();
      _autoScrollTimer = null;
      return;
    }
    final box = _listKey.currentContext?.findRenderObject();
    if (box is! RenderBox) return;
    const edge = 48.0;
    final h = box.size.height;
    final y = _boxEnd!.dy;
    final pos = _scroll.position;
    if (y < edge) {
      final ratio = ((edge - y) / edge).clamp(0.0, 1.0);
      final step = 4.0 + ratio * 16.0;
      final target = (_scroll.offset + step).clamp(0.0, pos.maxScrollExtent);
      if (target != _scroll.offset) {
        _scroll.jumpTo(target);
        _updateBoxSelection();
      }
    } else if (y > h - edge) {
      final ratio = ((y - (h - edge)) / edge).clamp(0.0, 1.0);
      final step = 4.0 + ratio * 16.0;
      final target = (_scroll.offset - step).clamp(0.0, pos.maxScrollExtent);
      if (target != _scroll.offset) {
        _scroll.jumpTo(target);
        _updateBoxSelection();
      }
    } else {
      timer.cancel();
      _autoScrollTimer = null;
    }
  }

  String? _pendingToggle;
  Offset? _pressPosition;

  void _boxDown(PointerDownEvent event) {
    if (event.buttons != kPrimaryButton) return;
    // 按在右边滚动条上：交给滚动条拖动，不开始框选。
    // （以前拖滚动条也会触发框选，每动一下都把整个列表重建一遍，滑块跟不上鼠标。）
    final list = _listKey.currentContext?.findRenderObject();
    if (list is RenderBox && event.localPosition.dx > list.size.width - 24) {
      return;
    }
    // 点在消息气泡/文字/按钮上时交给它们（选字、点按钮），只有空白处才开始框选。
    final hit = _contentAt(event.position);
    if (hit != null) {
      if (_selecting || HardwareKeyboard.instance.isControlPressed) {
        // 等松手再切换，避免拖动附件时先取消它的选中状态。
        _listFocus.requestFocus();
        _pendingToggle = hit;
        _pressPosition = event.position;
        return;
      }
      if (!HardwareKeyboard.instance.isShiftPressed) return;
    }
    _listFocus.requestFocus();
    _boxStartScrollOffset = _scroll.hasClients ? _scroll.offset : 0.0;
    setState(() {
      _beforeBox = HardwareKeyboard.instance.isControlPressed
          ? Set.of(_selected)
          : const {};
      if (_beforeBox.isEmpty) _selected.clear();
      _boxStart = event.localPosition;
      _boxEnd = event.localPosition;
    });
  }

  void _boxMove(PointerMoveEvent event) {
    if (_pendingToggle != null &&
        (event.position - _pressPosition!).distance > 4) {
      _pendingToggle = null;
    }
    if (_boxStart == null) return;
    _boxEnd = event.localPosition;
    _updateBoxSelection();
    final box = _listKey.currentContext?.findRenderObject();
    if (box is RenderBox) {
      final y = _boxEnd!.dy;
      if (y < 48 || y > box.size.height - 48) {
        _autoScrollTimer ??=
            Timer.periodic(const Duration(milliseconds: 16), _tickAutoScroll);
      } else {
        _autoScrollTimer?.cancel();
        _autoScrollTimer = null;
      }
    }
  }

  void _boxUp(PointerUpEvent event) {
    final hit = _pendingToggle;
    _pendingToggle = null;
    if (hit != null && _contentAt(event.position) == hit) {
      _listFocus.requestFocus();
      setState(() {
        if (!_selected.remove(hit)) _selected.add(hit);
      });
      return;
    }
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    if (_boxStart == null) return;
    if (_selected.isNotEmpty) _listFocus.requestFocus();
    final effStart = _effectiveBoxStart() ?? _boxStart!;
    final moved = ((_boxEnd ?? effStart) - effStart).distance > 4;
    setState(() {
      _boxStart = null;
      _boxEnd = null;
      if (!moved && _beforeBox.isEmpty) _selected.clear();
      _beforeBox = const {};
    });
  }

  void _boxCancel(PointerCancelEvent event) {
    _pendingToggle = null;
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    if (_boxStart == null) return;
    setState(() {
      _boxStart = null;
      _boxEnd = null;
      _beforeBox = const {};
    });
  }

  String? _contentAt(Offset global) {
    for (final entry in _contentKeys.entries) {
      final render = entry.value.currentContext?.findRenderObject();
      if (render is! RenderBox || !render.attached) continue;
      final local = render.globalToLocal(global);
      if ((Offset.zero & render.size).contains(local)) return entry.key;
    }
    return null;
  }

  bool get _draggingOut => _SelectionBar.draggingOut;

  List<ChatMessage> get _picked => app.chatStore
      .messagesOf(_id)
      .where((m) => _selected.contains(m.id))
      .toList();

  Future<void> _dragOut([ChatMessage? anchor]) async {
    if (_draggingOut) return;
    _pendingToggle = null;
    if (_dragging) setState(() => _dragging = false);
    final batch = anchor == null || _selected.contains(anchor.id);
    final device = _id;
    final dropped =
        await _SelectionBar.drag(app, batch ? _picked : [anchor], _toast);
    if (mounted && dropped && batch && _id == device) setState(_selected.clear);
  }

  Future<void> _copySelected() async {
    final device = _id;
    final copied = await _SelectionBar.copy(app, _picked, _toast);
    if (mounted && copied && _id == device) setState(_selected.clear);
  }

  @override
  Widget build(BuildContext context) {
    final messages = app.chatStore.messagesOf(_id);
    final name = widget.device.device.name;
    return DropTarget(
      onDragEntered: (_) {
        if (_draggingOut) return;
        setState(() => _dragging = true);
      },
      onDragExited: (_) {
        if (_draggingOut) return;
        setState(() => _dragging = false);
      },
      onDragDone: (details) {
        if (_draggingOut) return;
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
              if (!widget.compact)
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
                          Positioned.fill(child: _selectableList(messages)),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 14,
                            child: Center(
                              child: IgnorePointer(
                                ignoring: !_showJump || _selected.isNotEmpty,
                                child: AnimatedSlide(
                                  offset: _showJump && _selected.isEmpty
                                      ? Offset.zero
                                      : const Offset(0, 0.8),
                                  duration: const Duration(milliseconds: 320),
                                  curve: Curves.easeOutBack,
                                  child: AnimatedOpacity(
                                    opacity:
                                        _showJump && _selected.isEmpty ? 1 : 0,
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
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 260),
                switchInCurve: _ease,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: SlideTransition(
                    position: Tween(
                            begin: const Offset(0, 0.25), end: Offset.zero)
                        .animate(animation),
                    child: child,
                  ),
                ),
                child: _selected.isNotEmpty
                    ? _SelectionBar(
                        key: const ValueKey('selection'),
                        count: _selected.length,
                        onDrag: () => unawaited(_dragOut()),
                        onCopy: () => unawaited(_copySelected()),
                        onCancel: () => setState(_selected.clear),
                      )
                    : KeyedSubtree(
                        key: const ValueKey('composer'),
                        child: _composer(name),
                      ),
              ),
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

  Widget _selectableList(List<ChatMessage> messages) {
    final start = _effectiveBoxStart();
    final end = _boxEnd;
    final listBox = _listKey.currentContext?.findRenderObject();
    final maxH = listBox is RenderBox ? listBox.size.height : double.infinity;
    return Focus(
      focusNode: _listFocus,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent || _selected.isEmpty) {
          return KeyEventResult.ignored;
        }
        if (event.logicalKey == LogicalKeyboardKey.keyC &&
            HardwareKeyboard.instance.isControlPressed) {
          unawaited(_copySelected());
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          setState(_selected.clear);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Listener(
        key: _listKey,
        behavior: HitTestBehavior.translucent,
        onPointerDown: _boxDown,
        onPointerMove: _boxMove,
        onPointerUp: _boxUp,
        onPointerCancel: _boxCancel,
        child: ClipRect(
          child: Stack(
            children: [
              Positioned.fill(child: _messageList(messages)),
              if (start != null && end != null)
                Positioned.fromRect(
                  rect: Rect.fromPoints(
                    Offset(start.dx, start.dy.clamp(0.0, maxH)),
                    Offset(end.dx, end.dy.clamp(0.0, maxH)),
                  ),
                  child: IgnorePointer(
                    child: Container(
                      decoration: BoxDecoration(
                        color: context.ink.withValues(alpha: 0.06),
                        border: Border.all(
                            color: context.ink.withValues(alpha: 0.25)),
                        borderRadius: BorderRadius.circular(4),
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

  Widget _messageList(List<ChatMessage> messages) {
    final live = {for (final message in messages) message.id};
    _selected.retainAll(live);
    _itemKeys.removeWhere((id, _) => !live.contains(id));
    _contentKeys.removeWhere((id, _) => !live.contains(id));
    return ListView.custom(
      controller: _scroll,
      reverse: true,
      // 聊天记录最多几百条：全部提前排好版，总高度是准的，
      // 拖滚动条时滑块就能一直跟着鼠标（以前边滚边量高度，滑块会乱跳）。
      scrollCacheExtent: const ScrollCacheExtent.pixels(60000),
      padding: const EdgeInsets.fromLTRB(0, 12, 0, 20),
      childrenDelegate: SliverChildBuilderDelegate(
        (context, i) {
          final index = messages.length - 1 - i;
          final message = messages[index];
          final previous = index > 0 ? messages[index - 1] : null;
          final newDay = previous == null ||
              !_sameDay(previous.timestamp, message.timestamp);
          final grouped = previous != null &&
              !newDay &&
              previous.direction == message.direction &&
              message.timestamp.difference(previous.timestamp).inMinutes < 3;
          final itemKey =
              _itemKeys.putIfAbsent(message.id, () => GlobalKey());
          final contentKey =
              _contentKeys.putIfAbsent(message.id, () => GlobalKey());
          return KeyedSubtree(
            key: ValueKey(message.id),
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1680),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                      horizontal: widget.compact ? 8 : 28),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (newDay) _DateDivider(time: message.timestamp),
                      _MessageView(
                        onDragOut: () => unawaited(_dragOut(message)),
                        key: itemKey,
                        contentKey: contentKey,
                        appState: app,
                        message: message,
                        grouped: grouped,
                        selected: _selected.contains(message.id) ||
                            _flashId == message.id,
                        selecting: _selecting,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
        childCount: messages.length,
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
    final compact = widget.compact;
    return Padding(
      padding: compact
          ? const EdgeInsets.fromLTRB(8, 4, 8, 8)
          : const EdgeInsets.fromLTRB(24, 6, 24, 18),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1680),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 240),
            curve: _ease,
            padding: compact
                ? const EdgeInsets.fromLTRB(14, 8, 6, 6)
                : const EdgeInsets.fromLTRB(18, 12, 10, 10),
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(compact ? 18 : 24),
              border: Border.all(
                color: _focused
                    ? context.ink.withValues(alpha: dark ? 0.28 : 0.18)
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
                  maxLines: compact ? 4 : 8,
                  keyboardType: TextInputType.multiline,
                  onChanged: (value) {
                    app.draftStore.write(_draftKey, value);
                    setState(() {});
                  },
                  style: TextStyle(
                      fontFamily: context.bodyFont,
                      fontSize: 15,
                      height: 1.55,
                      color: context.ink),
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
                    if (widget.device.device.platform != 'windows')
                      _IconAction(
                        icon: Icons.folder_open_rounded,
                        tooltip: '手机最新',
                        onTap: () => unawaited(showMotionDialog<void>(
                          context: context,
                          builder: (_) => PhoneRecentDialog(
                            appState: app,
                            device: widget.device,
                          ),
                        )),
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

/// Computes the effective marquee start Y in viewport coordinates for a
/// `reverse: true` list when the scroll offset changes during dragging.
double marqueeEffectiveStartY(
  double startY,
  double startScrollOffset,
  double currentScrollOffset,
) =>
    startY + (currentScrollOffset - startScrollOffset);

class _SelectionBar extends StatelessWidget {
  // 聊天和收藏夹可能同时挂载，共用一个 OLE 拖出状态。
  static bool draggingOut = false;

  static Future<bool> drag(AppState app, List<ChatMessage> messages,
      ValueChanged<String> toast) async {
    if (draggingOut || !Platform.isWindows || messages.isEmpty) return false;
    draggingOut = true;
    Directory? temp;
    var dropped = false;
    try {
      final paths = desktopDragPaths(
          messages, messages.map((m) => m.id).toSet(), messages.first);
      final text = messages
          .where((m) => m.kind == ChatKind.text)
          .map((m) => m.textContent ?? '')
          .where((s) => s.trim().isNotEmpty)
          .join('\r\n');
      final payload = [...paths];
      if (text.isNotEmpty) {
        temp = Directory.systemTemp.createTempSync('yuanchuan_drag_');
        final summary = File(p.join(temp.path, '文本汇总.txt'));
        summary.writeAsStringSync(text);
        payload.add(summary.path);
      }
      if (payload.isEmpty) {
        toast('没有可拖出的本机文件');
        return false;
      }
      dropped = await TrayService.instance.dragFiles(payload);
      if (dropped && paths.isNotEmpty) app.markFilesUsed(paths);
      return dropped;
    } catch (error) {
      toast('拖出失败：$error');
      return false;
    } finally {
      draggingOut = false;
      if (temp != null) {
        void cleanup() {
          try {
            temp!.deleteSync(recursive: true);
          } on FileSystemException {
            // 接收方仍在读取时交给系统临时目录清理。
          }
        }

        // 微信等应用可能在 OLE 返回后才开始读取。
        if (dropped) {
          Timer(const Duration(minutes: 10), cleanup);
        } else {
          cleanup();
        }
      }
    }
  }

  static Future<bool> copy(AppState app, List<ChatMessage> messages,
      ValueChanged<String> toast) async {
    if (messages.isEmpty) return false;
    try {
      final files = [
        for (final message in messages)
          if (message.kind != ChatKind.text) localPathOf(message),
      ].whereType<String>().toList();
      final texts = [
        for (final message in messages)
          if (message.kind == ChatKind.text) message.textContent ?? '',
      ];
      final hasText = texts.any((text) => text.trim().isNotEmpty);
      final hasMedia = messages.any((message) => message.kind != ChatKind.text);
      if (Platform.isWindows && hasText && hasMedia) {
        final segments = <ClipboardSegment>[];
        for (final message in messages) {
          if (message.kind == ChatKind.text) {
            final text = message.textContent ?? '';
            if (text.isNotEmpty) segments.add(ClipboardSegment.text(text));
            continue;
          }
          final path = localPathOf(message);
          final name = message.fileName ?? '文件';
          if (message.kind == ChatKind.image && path != null) {
            final file = File(path);
            if (file.existsSync() && file.lengthSync() <= 1500 * 1024) {
              final mime = mimeForImagePath(name);
              segments.add(ClipboardSegment.image(
                dataUrl:
                    'data:$mime;base64,${base64Encode(file.readAsBytesSync())}',
                name: name,
                localPath: path,
              ));
              continue;
            }
          }
          segments.add(ClipboardSegment.file(name: name, path: path));
        }
        await WindowPresenter.copyCompositeToClipboard(
          buildCompositeHtmlFragment(segments),
          buildCompositePlainText(segments),
        );
        final used = [
          for (final message in messages)
            if (message.kind != ChatKind.text && localPathOf(message) != null)
              localPathOf(message)!,
        ];
        if (used.isNotEmpty) app.markFilesUsed(used);
        toast('已复制图文混排 ${messages.length} 条');
      } else if (hasText) {
        final buffer = StringBuffer();
        for (final message in messages) {
          if (buffer.isNotEmpty) buffer.writeln();
          buffer.write(message.kind == ChatKind.text
              ? (message.textContent ?? '')
              : '[${message.fileName ?? '文件'}]');
        }
        await Clipboard.setData(ClipboardData(text: buffer.toString()));
        toast('已复制 ${messages.length} 条');
      } else if (files.isNotEmpty) {
        await WindowPresenter.copyFilesToClipboard(files);
        app.markFilesUsed(files);
        toast('已复制 ${messages.length} 条');
      } else {
        toast('没有可复制的本机文件');
        return false;
      }
      return true;
    } catch (error) {
      toast('复制失败：$error');
      return false;
    }
  }

  static Widget handle(VoidCallback onDrag) => MouseRegion(
        cursor: SystemMouseCursors.grab,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) => onDrag(),
          child: const Padding(
            padding: EdgeInsets.all(8),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.open_in_new_rounded, size: 16),
              SizedBox(width: 4),
              Text('拖出'),
            ]),
          ),
        ),
      );

  final VoidCallback onDrag;

  const _SelectionBar({
    required this.onDrag,
    required this.count,
    required this.onCopy,
    required this.onCancel,
    super.key,
  });

  final int count;
  final VoidCallback onCopy;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 6, 24, 18),
      child: Center(
        child: Container(
          padding: const EdgeInsets.fromLTRB(18, 8, 8, 8),
          decoration: BoxDecoration(
            color: context.surface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: context.line),
            boxShadow: [
              BoxShadow(
                color:
                    Colors.black.withValues(alpha: context.isDark ? 0.5 : 0.08),
                blurRadius: 20,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('已选 $count 条',
                      style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: context.ink)),
                  handle(onDrag),
                  FilledButton.icon(
                    onPressed: onCopy,
                    icon: const Icon(Icons.content_copy_rounded, size: 16),
                    label: const Text('复制'),
                  ),
                  const SizedBox(width: 4),
                  _IconAction(
                      icon: Icons.close_rounded,
                      tooltip: '取消选择',
                      onTap: onCancel),
                ],
              )),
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
    final route = appState.transferManager.lastConnectionLabel(device.device.id);
    final name = device.device.name;
    final original = appState.deviceStore.originalNameOf(device.device.id);
    Widget title = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontFamily: context.titleFont,
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: context.ink),
          ),
        ),
        if (route != null) ...[
          const SizedBox(width: 7),
          Text(route, style: TextStyle(fontSize: 11, color: context.subtle)),
        ],
      ],
    );
    if (original != null && original != name) {
      title = Tooltip(message: original, child: title);
    }
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.line)),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 微信式：对方名字居中，干净；不再有“聊天”标题和设备切换条。
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 56),
            child: title,
          ),
          if (back != null)
            Align(
              alignment: Alignment.centerLeft,
              child: _IconAction(
                  icon: Icons.arrow_back_rounded, tooltip: '返回', onTap: back),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _UnusedButton(appState: appState, device: device),
                ChatMoreButton(appState:appState,deviceId:device.device.id),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 顶栏的 ✓：还有没用过的收到文件时显示数量，点开是待处理列表。
class _UnusedButton extends StatelessWidget {
  const _UnusedButton({required this.appState, required this.device});

  final AppState appState;
  final DiscoveredDevice device;

  @override
  Widget build(BuildContext context) {
    final unused = appState.chatStore.unusedOf(device.device.id);
    final count = unused.length;
    return Tooltip(
      message: count == 0 ? '收到的文件都用过了' : '$count 个文件还没用',
      waitDuration: const Duration(milliseconds: 300),
      child: Pressable(
        scale: 0.86,
        onTap: count == 0
            ? null
            : () => unawaited(showUnusedSheet(context, appState, device)),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          height: 30,
          padding: EdgeInsets.symmetric(horizontal: count == 0 ? 6 : 10),
          margin: const EdgeInsets.only(right: 2),
          decoration: BoxDecoration(
            color: count == 0 ? Colors.transparent : context.chip,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                count == 0
                    ? Icons.check_circle_outline_rounded
                    : Icons.check_circle_outline,
                size: 18,
                color: count == 0 ? context.subtle : context.accent,
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 220),
                child: count == 0
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(left: 5),
                        child: Text('$count',
                            style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: context.ink)),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 待处理列表：所有还没用过的收到文件。可以全部标已用、勾选几个标已用，
/// 或者点某一条直接跳到聊天里的位置。
Future<void> showUnusedSheet(
    BuildContext context, AppState app, DiscoveredDevice device) async {
  final store = app.chatStore;
  final picked = <String>{};
  final jumpTo = await showMotionDialog<String>(
    context: context,
    builder: (dialogContext) => AnimatedBuilder(
      animation: store,
      builder: (dialogContext, _) {
        final items = store.unusedOf(device.device.id);
        return StatefulBuilder(
          builder: (dialogContext, setLocal) => AlertDialog(
            title: Text('还没用过的文件（${items.length}）'),
            contentPadding: const EdgeInsets.fromLTRB(12, 16, 12, 0),
            content: SizedBox(
              width: 420,
              height: 380,
              child: items.isEmpty
                  ? const Center(child: Text('都处理完了'))
                  : ListView.builder(
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final message = items[index];
                        final checked = picked.contains(message.id);
                        final thumb = messageImage(message,
                            maxWidth: 44,
                            maxHeight: 44,
                            radius: BorderRadius.circular(8));
                        return ListTile(
                          dense: true,
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 4),
                          leading: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Checkbox(
                                value: checked,
                                onChanged: (value) => setLocal(() => value == true
                                    ? picked.add(message.id)
                                    : picked.remove(message.id)),
                              ),
                              SizedBox(
                                width: 44,
                                height: 44,
                                child: thumb ??
                                    Icon(_fileIcon(message.fileName),
                                        color: context.subtle),
                              ),
                            ],
                          ),
                          title: Text(message.fileName ?? '文件',
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                              '${_dayLabel(message.timestamp)} ${_clock(message.timestamp)} · ${formatBytes(message.size)}'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          // 点这一条：关掉列表，跳到聊天里它的位置。
                          onTap: () => Navigator.pop(dialogContext, message.id),
                        );
                      },
                    ),
            ),
            actions: [
              TextButton(
                onPressed: picked.isEmpty
                    ? null
                    : () {
                        store.markUsed(picked);
                        setLocal(picked.clear);
                      },
                child: Text(
                    picked.isEmpty ? '选中的标为已用' : '将选中的 ${picked.length} 个标为已用'),
              ),
              FilledButton(
                onPressed: items.isEmpty
                    ? null
                    : () {
                        store.markUsed(items.map((m) => m.id));
                        Navigator.pop(dialogContext);
                      },
                child: const Text('全部标为已用'),
              ),
            ],
          ),
        );
      },
    ),
  );
  if (jumpTo != null) _jumpRequests.add(jumpTo);
}

/// 列表里点了某条：聊天区收到后滚动过去并闪一下。
final _jumpRequests = StreamController<String>.broadcast();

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
                    fontFamily: context.titleFont,
                    fontSize: 24,
                    fontWeight: FontWeight.w600,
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
                    letterSpacing: 0.6,
                    fontWeight: FontWeight.w500,
                    color: context.subtle)),
          ),
          Expanded(child: Divider(height: 1, color: context.line)),
        ],
      ),
    );
  }
}

/// 按聊天顺序收集可拖出的附件，保留不同目录的同名文件。
List<String> desktopDragPaths(
  Iterable<ChatMessage> messages,
  Set<String> selected,
  ChatMessage anchor,
) {
  final batch = selected.contains(anchor.id);
  final candidates = batch ? messages : [anchor];
  return <String>{
    for (final message in candidates)
      if ((!batch || selected.contains(message.id)) &&
          message.kind != ChatKind.text &&
          (message.direction == ChatDirection.send ||
              message.status == ChatStatus.received))
        if (localPathOf(message) case final String path) path,
  }.toList();
}

/// 一条消息：内容 + 下面一行（时间 · 复制 · 备注 [· 打开文件夹]），一直显示。
class _MessageView extends StatefulWidget {
  final VoidCallback onDragOut;

  const _MessageView({
    required this.onDragOut,
    required this.contentKey,
    required this.appState,
    required this.message,
    required this.grouped,
    this.selected = false,
    this.selecting = false,
    super.key,
  });

  final GlobalKey contentKey;
  final AppState appState;
  final ChatMessage message;
  final bool grouped;
  final bool selected;
  final bool selecting;

  @override
  State<_MessageView> createState() => _MessageViewState();
}

class _MessageViewState extends State<_MessageView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _enter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 460),
    value:
        DateTime.now().difference(widget.message.timestamp).inSeconds.abs() < 4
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
    final id = m.transferId ?? m.id;
    for (final record in widget.appState.transferManager.records) {
      if (record.id == id) return record;
    }
    return null;
  }

  bool get _canCopy {
    if (m.kind == ChatKind.text) return (m.textContent ?? '').isNotEmpty;
    return Platform.isWindows && localPathOf(m) != null;
  }

  Future<void> _copy() async {
    try {
      if (m.kind == ChatKind.text) {
        await Clipboard.setData(ClipboardData(text: m.textContent ?? ''));
      } else {
        await WindowPresenter.copyFilesToClipboard([localPathOf(m)!]);
        widget.appState.markFilesUsed([localPathOf(m)!]);
      }
      if (!mounted) return;
      setState(() => _copied = true);
      _copiedTimer?.cancel();
      _copiedTimer = Timer(const Duration(milliseconds: 1400), () {
        if (mounted) setState(() => _copied = false);
      });
    } catch (_) {}
  }

  Future<void> _open() async {
    // 图片：应用里直接看（可缩放、可画笔标注）；其他文件交给系统默认程序。
    if (m.kind == ChatKind.image) {
      await showImageViewer(context, widget.appState, m);
      return;
    }
    final ok = await openMessageFile(context, m);
    if (ok) widget.appState.chatStore.markFileOpened(m.id);
  }

  @override
  Widget build(BuildContext context) {
    final sending = m.direction == ChatDirection.send;
    final record = _record;
    final body = sending ? _sentBody(record) : _receivedBody(record);
    final note = m.note;
    final meta = Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 2,
        children: [
          Text(_clock(m.timestamp),
              style: TextStyle(fontSize: 11, color: context.subtle)),
          if (m.source != null) ...[
            const SizedBox(width: 6),
            Icon(Icons.sync_rounded, size: 12, color: context.subtle),
            Text(' ${m.source}',
                style: TextStyle(fontSize: 11, color: context.subtle)),
          ],
          const SizedBox(width: 6),
          if (_canCopy)
            _MiniAction(
              icon: _copied ? Icons.check_rounded : Icons.content_copy_rounded,
              tooltip: _copied ? '已复制' : '复制',
              onTap: () => unawaited(_copy()),
            ),
          _MiniAction(
            icon: Icons.bookmark_border_rounded,
            tooltip: (note ?? '').isEmpty ? '备注（加入收藏夹）' : '修改备注',
            active: (note ?? '').isNotEmpty,
            onTap: () =>
                unawaited(editMessageNote(context, widget.appState, m)),
          ),
          if (m.kind == ChatKind.text &&
              Platform.isWindows &&
              parseShareLink(m.textContent ?? '') != null)
            _MiniAction(
              icon: Icons.cloud_download_outlined,
              tooltip: '用网盘下载打开这个链接',
              onTap: () => openNetdiskLink?.call(m.textContent ?? ''),
            ),
          if (m.kind != ChatKind.text && localPathOf(m) != null)
            _MiniAction(
              icon: Icons.folder_open_rounded,
              tooltip: '在文件夹中显示',
              onTap: () => unawaited(revealMessageFile(context, m)),
            ),
        ],
      ),
    );
    final noteChip = (note ?? '').isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 420),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: context.chip,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.bookmark_border_rounded, size: 13, color: context.ink),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(note!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style:
                            TextStyle(fontSize: 12.5, color: context.ink)),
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
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        margin: EdgeInsets.only(top: widget.grouped ? 4 : 16),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: widget.selected
              ? context.ink.withValues(alpha: context.isDark ? 0.12 : 0.06)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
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
              child: Align(
                alignment:
                    sending ? Alignment.centerRight : Alignment.centerLeft,
                child: KeyedSubtree(
                  key: widget.contentKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: sending
                        ? CrossAxisAlignment.end
                        : CrossAxisAlignment.start,
                    children: [
                      body,
                      if (noteChip != null) noteChip,
                      IgnorePointer(ignoring: widget.selecting, child: meta),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _messageText(String text, {required TextStyle style}) =>
      widget.selecting
          ? Text(text, style: style)
          : SelectableText(text, style: style);

  Widget _sentBody(TransferRecord? record) {
    if (m.kind == ChatKind.text) {
      return LayoutBuilder(
        builder: (context, constraints) => Container(
          constraints: BoxConstraints(
            maxWidth: (constraints.maxWidth * 0.72).clamp(320.0, 960.0),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          decoration: BoxDecoration(
            color: context.bubbleSend,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _messageText(
                m.textContent ?? m.fileName ?? '',
                style: TextStyle(
                    fontFamily: context.bodyFont,
                    fontSize: 15.5,
                    height: 1.6,
                    color: context.ink),
              ),
              ..._status(record),
            ],
          ),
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
          LayoutBuilder(
            builder: (context, constraints) => ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: (constraints.maxWidth * 0.82).clamp(320.0, 1120.0),
              ),
              child: _messageText(
                m.textContent ?? m.fileName ?? '',
                style: TextStyle(
                    fontFamily: context.bodyFont,
                    fontSize: 15.5,
                    height: 1.75,
                    color: context.ink),
              ),
            ),
          )
        else
          _attachment(),
        ..._status(record),
      ],
    );
  }

  /// 只在需要注意时才显示状态。“已发送 / 已接收”这类常态不显示。
  List<Widget> _status(TransferRecord? record) {
    final error = record?.error ?? m.error;
    if (m.status == ChatStatus.failed) {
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
    // 对方不在线：消息已经在本机发件箱里，显示一个小时钟即可。
    if (record == null || record.status == TransferStatus.waiting ||
        record.status == TransferStatus.connecting ||
        record.status == TransferStatus.hashing) {
      return [
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.schedule_rounded, size: 13, color: context.subtle),
              const SizedBox(width: 4),
              Text(widget.appState.isOnline(m.deviceId) ? '发送中' : '对方上线后送达',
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
    // 自己发出的文件本来就在本机：还没送达（对方离线）也能打开、拖出。
    final ready = m.finalized || m.direction == ChatDirection.send;
    final clickable = ready && canOpenMessage(m);
    final draggable = (m.direction == ChatDirection.send ||
            m.status == ChatStatus.received) &&
        localPathOf(m) != null;
    final image = messageImage(m, onError: _fileCard);
    final child = image ?? _fileCard();
    return _HoverLift(
      hover: _hover && clickable,
      child: Tooltip(
        message: !draggable
            ? ''
            : widget.selected && widget.selecting
                ? '按住拖出所有已选文件和图片'
                : '点击打开 · 按住拖出',
        waitDuration: const Duration(milliseconds: 800),
        child: GestureDetector(
          onTap: clickable && !widget.selecting
              ? () {
                  if (!HardwareKeyboard.instance.isControlPressed) {
                    unawaited(_open());
                  }
                }
              : null,
          onPanStart: draggable ? (_) => widget.onDragOut() : null,
          child: MouseRegion(
            cursor: draggable
                ? SystemMouseCursors.grab
                : (clickable
                    ? SystemMouseCursors.click
                    : SystemMouseCursors.basic),
            child: child,
          ),
        ),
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
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: context.ink),
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    Text(formatBytes(m.size),
                        style:
                            TextStyle(fontSize: 11.5, color: context.subtle)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 写 / 改 / 删备注。有备注的消息自动进收藏夹；清空备注就移出。
Future<void> editMessageNote(
    BuildContext context, AppState app, ChatMessage message) async {
  final controller = TextEditingController(text: message.note ?? '');
  final store = app.chatStore;
  String? folder = store.folderOf(message.id);
  final result = await showMotionDialog<(String, String?)>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setLocal) => AlertDialog(
        title: Text((message.note ?? '').isEmpty ? '添加备注' : '修改备注'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: controller,
                autofocus: true,
                minLines: 1,
                maxLines: 4,
                decoration: const InputDecoration(hintText: '写点什么，方便以后找'),
                onSubmitted: (text) =>
                    Navigator.pop(dialogContext, (text, folder)),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String?>(
                initialValue: folder,
                decoration: const InputDecoration(
                    isDense: true, labelText: '收藏夹文件夹'),
                items: [
                  const DropdownMenuItem<String?>(
                      value: null, child: Text('未分类')),
                  for (final name in store.favoriteFolders)
                    DropdownMenuItem<String?>(value: name, child: Text(name)),
                ],
                onChanged: (value) => setLocal(() => folder = value),
              ),
            ],
          ),
        ),
        actions: [
          if ((message.note ?? '').isNotEmpty)
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, ('', null)),
              child: const Text('删除备注'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, (controller.text, folder)),
            child: const Text('保存'),
          ),
        ],
      ),
    ),
  );
  if (result == null) return;
  store.setNote(message.id, result.$1);
  if (result.$1.trim().isNotEmpty) store.moveToFolder(message.id, result.$2);
}

// ───────────────────────── 收藏夹 ─────────────────────────
//
// 有备注的消息都在这里。左边是文件夹（全部 / 未分类 / 自建文件夹），
// 右边是收藏列表，顶部搜索同时搜备注、正文和文件名。

class _FavoritesPane extends StatefulWidget {
  const _FavoritesPane({required this.appState, required this.onJump});

  final AppState appState;
  final void Function(String deviceId) onJump;

  @override
  State<_FavoritesPane> createState() => _FavoritesPaneState();
}

const _allFolder = '\u0000all';
const _noFolder = '\u0000none';

class _FavoritesPaneState extends State<_FavoritesPane> {
  final _search = TextEditingController();
  String _folder = _allFolder;
  final _selected = <String>{};

  void _toggle(String id) => setState(() {
        if (!_selected.remove(id)) _selected.add(id);
      });

  Future<void> _operate(List<ChatMessage> messages,
      {required bool drag}) async {
    final ok = drag
        ? await _SelectionBar.drag(widget.appState, messages, _toast)
        : await _SelectionBar.copy(widget.appState, messages, _toast);
    if (ok && mounted) setState(_selected.clear);
  }

  ChatStore get store => widget.appState.chatStore;

  @override
  void initState() {
    super.initState();
    store.addListener(_changed);
  }

  @override
  void dispose() {
    store.removeListener(_changed);
    _search.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (_folder != _allFolder &&
        _folder != _noFolder &&
        !store.favoriteFolders.contains(_folder)) {
      _folder = _allFolder;
    }
    setState(() {});
  }

  Future<String?> _askName(String title, {String initial = ''}) {
    final controller = TextEditingController(text: initial);
    return showMotionDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: '文件夹名称'),
          onSubmitted: (text) => Navigator.pop(dialogContext, text),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  Future<void> _newFolder() async {
    final name = await _askName('新建文件夹');
    if (name == null || name.trim().isEmpty) return;
    if (!store.createFolder(name)) {
      _toast('已经有同名文件夹了');
      return;
    }
    setState(() => _folder = name.trim());
  }

  Future<void> _folderMenu(String name, Offset position) async {
    final overlay = Overlay.of(context).context.findRenderObject();
    if (overlay is! RenderBox) return;
    final local = overlay.globalToLocal(position);
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
          Rect.fromPoints(local, local), Offset.zero & overlay.size),
      items: const [
        PopupMenuItem(value: 'up', child: Text('上移')),
        PopupMenuItem(value: 'down', child: Text('下移')),
        PopupMenuItem(value: 'rename', child: Text('重命名')),
        PopupMenuItem(value: 'delete', child: Text('删除文件夹')),
      ],
    );
    if (!mounted || action == null) return;
    if (action == 'up' || action == 'down') {
      final from = store.favoriteFolders.indexOf(name);
      store.reorderFolder(from, from + (action == 'up' ? -1 : 1));
      return;
    }
    if (action == 'rename') {
      final next = await _askName('重命名', initial: name);
      if (next == null || next.trim().isEmpty) return;
      if (!store.renameFolder(name, next)) _toast('名字无效或重名');
      if (_folder == name) setState(() => _folder = next.trim());
    } else {
      store.deleteFolder(name);
      _toast('文件夹已删除，里面的收藏移到“未分类”');
    }
  }

  void _toast(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  List<ChatMessage> _visible() {
    final query = _search.text.trim().toLowerCase();
    return store.notedMessages.where((message) {
      final folder = store.folderOf(message.id);
      if (_folder == _noFolder && folder != null) return false;
      if (_folder != _allFolder && _folder != _noFolder && folder != _folder) {
        return false;
      }
      if (query.isEmpty) return true;
      return [
        message.note,
        message.textContent,
        message.fileName,
      ].any((value) => (value ?? '').toLowerCase().contains(query));
    }).toList();
  }

  int _countIn(String folder) {
    final all = store.notedMessages;
    if (folder == _allFolder) return all.length;
    if (folder == _noFolder) {
      return all.where((m) => store.folderOf(m.id) == null).length;
    }
    return all.where((m) => store.folderOf(m.id) == folder).length;
  }

  String _deviceName(String id) {
    for (final device in widget.appState.devices) {
      if (device.device.id == id) return device.device.name;
    }
    return '已删除的设备';
  }

  @override
  Widget build(BuildContext context) {
    final items = _visible();
    _selected.retainAll(items.map((m) => m.id));
    final picked = items.where((m) => _selected.contains(m.id)).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PaneHeader(title: '收藏夹', trailing: [
          _IconAction(
            icon: Icons.create_new_folder_outlined,
            tooltip: '新建文件夹',
            onTap: () => unawaited(_newFolder()),
          ),
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
          child: TextField(
            controller: _search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              isDense: true,
              hintText: '搜索备注、内容或文件名',
              prefixIcon:
                  Icon(Icons.search_rounded, size: 20, color: context.subtle),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : _IconAction(
                      icon: Icons.close_rounded,
                      tooltip: '清空',
                      onTap: () => setState(_search.clear),
                    ),
            ),
          ),
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 190,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(12, 0, 8, 16),
                  children: [
                    _FolderTile(
                      icon: Icons.bookmarks_outlined,
                      label: '全部',
                      count: _countIn(_allFolder),
                      selected: _folder == _allFolder,
                      onTap: () => setState(() => _folder = _allFolder),
                    ),
                    _FolderTile(
                      icon: Icons.inbox_outlined,
                      label: '未分类',
                      count: _countIn(_noFolder),
                      selected: _folder == _noFolder,
                      onTap: () => setState(() => _folder = _noFolder),
                    ),
                    if (store.favoriteFolders.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Divider(height: 1, color: context.line),
                      ),
                    ReorderableListView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      buildDefaultDragHandles: false,
                      itemCount: store.favoriteFolders.length,
                      onReorderItem: store.reorderFolder,
                      itemBuilder: (context, index) {
                        final name = store.favoriteFolders[index];
                        return ReorderableDragStartListener(
                          key: ValueKey(name),
                          index: index,
                          child: DragTarget<String>(
                            onAcceptWithDetails: (details) =>
                                store.moveToFolder(details.data, name),
                            builder: (context, candidates, _) => _FolderTile(
                              icon: Icons.folder_outlined,
                              label: name,
                              count: _countIn(name),
                              selected: _folder == name,
                              highlighted: candidates.isNotEmpty,
                              onTap: () => setState(() => _folder = name),
                              onSecondary: (position) =>
                                  unawaited(_folderMenu(name, position)),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
              VerticalDivider(width: 1, color: context.line),
              Expanded(
                child: items.isEmpty
                    ? Center(
                        child: Entrance(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.bookmark_border_rounded,
                                  size: 44,
                                  color: context.subtle.withValues(alpha: 0.5)),
                              const SizedBox(height: 10),
                              Text(
                                _search.text.isNotEmpty
                                    ? '没有找到'
                                    : '在消息下面点书签图标写备注，就会收藏到这里',
                                style: TextStyle(
                                    fontSize: 13, color: context.subtle),
                              ),
                            ],
                          ),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 0, 20, 20),
                        itemCount: items.length,
                        itemBuilder: (context, index) {
                          final message = items[index];
                          final card = _FavoriteCard(
                            selected: _selected.contains(message.id),
                            selecting: picked.isNotEmpty,
                            onToggle: () => _toggle(message.id),
                            appState: widget.appState,
                            message: message,
                            deviceName: _deviceName(message.deviceId),
                            folder: store.folderOf(message.id),
                            onJump: () => widget.onJump(message.deviceId),
                          );
                          return Entrance(
                            key: ValueKey(message.id),
                            delay: Duration(
                                milliseconds: 30 * (index < 10 ? index : 10)),
                            // 拖到左边文件夹上即可归类。
                            child: Stack(children: [
                              Draggable<String>(
                                data: message.id,
                                feedback: Material(
                                  color: Colors.transparent,
                                  child: Opacity(
                                    opacity: 0.85,
                                    child: SizedBox(width: 320, child: card),
                                  ),
                                ),
                                childWhenDragging:
                                    Opacity(opacity: 0.35, child: card),
                                child: card,
                              ),
                              if (message.kind != ChatKind.text &&
                                  !favoritePending(message) &&
                                  localPathOf(message) != null)
                                Positioned(
                                  bottom: 18,
                                  right: 10,
                                  child: _SelectionBar.handle(() => unawaited(
                                      _operate(
                                          _selected.contains(message.id)
                                              ? picked
                                              : [message],
                                          drag: true))),
                                ),
                            ]),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
        if (picked.isNotEmpty)
          _SelectionBar(
            count: picked.length,
            onCopy: () => unawaited(_operate(picked, drag: false)),
            onDrag: () => unawaited(_operate(picked, drag: true)),
            onCancel: () => setState(_selected.clear),
          ),
      ],
    );
  }
}

class _FolderTile extends StatefulWidget {
  const _FolderTile({
    required this.icon,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
    this.highlighted = false,
    this.onSecondary,
  });

  final IconData icon;
  final String label;
  final int count;
  final bool selected;
  final bool highlighted;
  final VoidCallback onTap;
  final void Function(Offset position)? onSecondary;

  @override
  State<_FolderTile> createState() => _FolderTileState();
}

class _FolderTileState extends State<_FolderTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final on = widget.selected || widget.highlighted;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        onSecondaryTapDown: widget.onSecondary == null
            ? null
            : (details) => widget.onSecondary!(details.globalPosition),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          margin: const EdgeInsets.symmetric(vertical: 2),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: on
                ? context.chip
                : (_hover
                    ? context.chipHover.withValues(alpha: 0.5)
                    : Colors.transparent),
            borderRadius: BorderRadius.circular(12),
            border: widget.highlighted
                ? Border.all(color: context.ink.withValues(alpha: 0.3))
                : null,
          ),
          child: Row(
            children: [
              Icon(widget.icon,
                  size: 18, color: on ? context.ink : context.subtle),
              const SizedBox(width: 10),
              Expanded(
                child: Text(widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                        color: on ? context.ink : context.subtle)),
              ),
              Text('${widget.count}',
                  style: TextStyle(fontSize: 12, color: context.subtle)),
            ],
          ),
        ),
      ),
    );
  }
}

class _FavoriteCard extends StatefulWidget {
  final bool selected;
  final bool selecting;
  final VoidCallback onToggle;

  const _FavoriteCard({
    required this.selected,
    required this.selecting,
    required this.onToggle,
    required this.appState,
    required this.message,
    required this.deviceName,
    required this.folder,
    required this.onJump,
  });

  final AppState appState;
  final ChatMessage message;
  final String deviceName;
  final String? folder;
  final VoidCallback onJump;

  @override
  State<_FavoriteCard> createState() => _FavoriteCardState();
}

class _FavoriteCardState extends State<_FavoriteCard> {
  bool _hover = false;

  ChatMessage get m => widget.message;

  void _toast(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  /// 复制收藏：文字复制正文；图片复制图片本身（小图走图文混排剪贴板，
  /// 与聊天里「复制所选」同一套机制；大图退回文件复制）。
  Future<void> _copyFavorite() async {
    try {
      if (m.kind == ChatKind.text) {
        await Clipboard.setData(ClipboardData(text: m.textContent ?? ''));
      } else {
        final path = localPathOf(m);
        if (path == null) {
          _toast('文件还没同步到本机');
          return;
        }
        final file = File(path);
        if (m.kind == ChatKind.image &&
            Platform.isWindows &&
            file.lengthSync() <= 1500 * 1024) {
          final name = m.fileName ?? '图片';
          final segments = [
            ClipboardSegment.image(
              dataUrl:
                  'data:${mimeForImagePath(name)};base64,${base64Encode(file.readAsBytesSync())}',
              name: name,
              localPath: path,
            ),
          ];
          await WindowPresenter.copyCompositeToClipboard(
            buildCompositeHtmlFragment(segments),
            buildCompositePlainText(segments),
          );
        } else {
          await WindowPresenter.copyFilesToClipboard([path]);
        }
        widget.appState.markFilesUsed([path]);
      }
      _toast('已复制');
    } catch (error) {
      _toast('复制失败：$error');
    }
  }

  /// 下载收藏文件：复制一份到本机保存位置（设置里的「保存位置」），
  /// 同名自动加序号，不覆盖已有文件。
  Future<void> _downloadFavorite() async {
    final path = localPathOf(m);
    if (path == null) {
      _toast('文件还没同步到本机');
      return;
    }
    try {
      final dir = await widget.appState.gateway.receiveDirectory();
      final name = m.fileName ?? p.basename(path);
      var target = File(p.join(dir.path, name));
      if (target.path != path) {
        var n = 1;
        final dot = name.lastIndexOf('.');
        final stem = dot > 0 ? name.substring(0, dot) : name;
        final ext = dot > 0 ? name.substring(dot) : '';
        while (target.existsSync()) {
          target = File(p.join(dir.path, '$stem ($n)$ext'));
          n++;
        }
        await File(path).copy(target.path);
      }
      _toast('已保存到 ${target.path}');
    } catch (error) {
      _toast('保存失败：$error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final pending = favoritePending(m);
    final image = pending
        ? null
        : messageImage(m,
            maxWidth: 160, maxHeight: 110, radius: BorderRadius.circular(10));
    final content = m.kind == ChatKind.text
        ? Text(m.textContent ?? '',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13.5, height: 1.5, color: context.ink))
        : (image ??
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(_fileIcon(m.fileName), size: 18, color: context.ink),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(m.fileName ?? '文件',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13.5, color: context.ink)),
                ),
                const SizedBox(width: 8),
                Text(formatBytes(m.size),
                    style: TextStyle(fontSize: 11.5, color: context.subtle)),
              ],
            ));
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (widget.selecting || HardwareKeyboard.instance.isControlPressed) {
          widget.onToggle();
        }
      },
      child: MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: _ease,
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
            decoration: BoxDecoration(
              color: widget.selected ? context.chip : context.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                  color: _hover
                      ? context.ink.withValues(alpha: 0.2)
                      : context.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _MiniAction(
                      icon: widget.selected
                          ? Icons.check_circle
                          : Icons.circle_outlined,
                      tooltip: '选择收藏',
                      onTap: widget.onToggle,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(m.note ?? '',
                          style: TextStyle(
                              fontFamily: context.titleFont,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: context.ink)),
                    ),
                    if (!widget.selecting)
                      AnimatedOpacity(
                        opacity: _hover ? 1 : 0.0,
                        duration: const Duration(milliseconds: 150),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (m.kind == ChatKind.text &&
                                (m.textContent ?? '').isNotEmpty)
                              _MiniAction(
                                icon: Icons.content_copy_outlined,
                                tooltip: '复制文字',
                                onTap: () => unawaited(_copyFavorite()),
                              ),
                            if (m.kind == ChatKind.image &&
                                !pending &&
                                localPathOf(m) != null)
                              _MiniAction(
                                icon: Icons.content_copy_outlined,
                                tooltip: '复制图片',
                                onTap: () => unawaited(_copyFavorite()),
                              ),
                            if (m.kind == ChatKind.file &&
                                !pending &&
                                localPathOf(m) != null)
                              _MiniAction(
                                icon: Icons.download_outlined,
                                tooltip: '下载到本地',
                                onTap: () => unawaited(_downloadFavorite()),
                              ),
                            _MiniAction(
                              icon: Icons.edit_outlined,
                              tooltip: '修改备注',
                              onTap: () => unawaited(
                                  editMessageNote(context, widget.appState, m)),
                            ),
                            _MiniAction(
                              icon: Icons.chat_bubble_outline_rounded,
                              tooltip: '回到聊天',
                              onTap: widget.onJump,
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                GestureDetector(
                  onTap: !widget.selecting &&
                          !pending &&
                          m.kind != ChatKind.text &&
                          canOpenMessage(m)
                      ? () async {
                          if (HardwareKeyboard.instance.isControlPressed) {
                            widget.onToggle();
                            return;
                          }
                          final ok = await openMessageFile(context, m);
                          if (ok) {
                            widget.appState.chatStore.markFileOpened(m.id);
                          }
                        }
                      : null,
                  child: content,
                ),
                const SizedBox(height: 10),
                Padding(
                    padding: EdgeInsets.only(
                        right:
                            image != null || m.kind == ChatKind.file ? 80 : 0),
                    child: Text(
                      [
                        m.direction == ChatDirection.send
                            ? '我发给 ${widget.deviceName}'
                            : '来自 ${widget.deviceName}',
                        '${_dayLabel(m.timestamp)} ${_clock(m.timestamp)}',
                        if (pending) '待同步',
                        widget.folder ?? '未分类',
                      ].join(' · '),
                      style: TextStyle(fontSize: 11.5, color: context.subtle),
                    )),
              ],
            ),
          )),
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
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;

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
                key: ValueKey(icon),
                size: 15,
                color: active ? context.ink : context.subtle),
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
                    fontWeight: FontWeight.w600,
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
  final local = overlay.globalToLocal(position);
  final value = await showMenu<String>(
    context: context,
    position: RelativeRect.fromRect(
      Rect.fromPoints(local, local),
      Offset.zero & overlay.size,
    ),
    items: const [
      PopupMenuItem(value: 'remark', child: Text('设置备注')),
      PopupMenuItem(value: 'clear', child: Text('清空聊天记录')),
      PopupMenuItem(value: 'remove', child: Text('删除设备')),
    ],
  );
  if (!context.mounted || value == null) return;
  final id = device.device.id;
  if (value == 'clear') {
    final ok = await showMotionDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('清空和「${device.device.name}」的聊天记录？'),
        content: const Text('只删除本机上的聊天记录，已收到的文件不会被删除。清空后无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialogContext).colorScheme.error),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok == true) {
      app.chatStore.clearConversation(id);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('聊天记录已清空')));
      }
    }
    return;
  }
  if (value == 'remark') {
    final controller =
        TextEditingController(text: app.deviceStore.remarkOf(id) ?? '');
    final remark = await showMotionDialog<String>(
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
  final confirmed = await showMotionDialog<bool>(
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
