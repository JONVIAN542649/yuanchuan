// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../models/chat_models.dart';
import '../models/transfer_models.dart';
import '../services/app_state.dart';
import '../services/plugin_registry.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import 'ai_assistant_page.dart';
import 'devices_page.dart' show openChat;
import '../services/update_service.dart';
import 'settings_page.dart';
import 'mobile_library.dart';
import 'plugin_manager_page.dart';
import 'update_page.dart';

class MobileHome extends StatefulWidget {
  const MobileHome({required this.appState, super.key});

  final AppState appState;

  @override
  State<MobileHome> createState() => _MobileHomeState();
}

class _MobileHomeState extends State<MobileHome> {
  AppState get appState => widget.appState;
  bool _updateShown = false;

  int _tab = 0;

  @override
  void initState() {
    super.initState();
    final from = updatedFromVersion;
    if (from != null) {
      updatedFromVersion = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('已从 $from 更新到 $appVersion')));
      });
    }
    appState.onUpdateAvailable = (release) {
      if (_updateShown || !mounted) return;
      _updateShown = true;
      showMotionDialog<bool>(
        context: context,
        builder: (_) => UpdateDialog(
            release: release, beforeInstall: widget.appState.flushPending),
      );
    };
  }

  @override
  void dispose() {
    appState.onUpdateAvailable = null;
    super.dispose();
  }

  String _greeting() {
    final h = DateTime.now().hour;
    if (h < 5) return '夜深了';
    if (h < 11) return '早上好';
    if (h < 14) return '中午好';
    if (h < 18) return '下午好';
    return '晚上好';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        appState,
        appState.chatStore,
        appState.pluginRegistry,
        appState.anyConfig
      ]),
      builder: (context, _) {
        final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
        return Scaffold(
          backgroundColor: context.canvas,
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                Expanded(
                  child: MobileTabFadeSwitcher(
                    index: _tab,
                    child: IndexedStack(
                      index: _tab,
                      children: [
                        _HomeTab(
                          appState: appState,
                          greeting: _greeting(),
                          onOpenSettings: () => setState(() => _tab = 2),
                        ),
                        AiAssistantPage(appState: appState, embedded: true, visible:_tab==1),
                        SettingsPage(appState: appState),
                      ],
                    ),
                  ),
                ),
                if (!keyboardOpen)
                  _BottomBar(
                    index: _tab,
                    aiLabel: appState.anyConfig.assistantName,
                    onSelect: (index) => setState(() => _tab = index),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 首页内容：标识栏 / 问候 / 在线状态 / 会话 / 插件。
class _HomeTab extends StatelessWidget {
  const _HomeTab({
    required this.appState,
    required this.greeting,
    required this.onOpenSettings,
  });

  final AppState appState;
  final String greeting;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final devices = appState.devices;
    final name = appState.identityService.identity.name;
    final quickPlugins = appState.pluginRegistry.visiblePlugins;
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 10, 8, 0),
            child: Row(
              children: [
                const BrandMark(size: 30),
                const SizedBox(width: 10),
                Text('原传',
                    style: TextStyle(
                        fontFamily: context.titleFont,
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        color: context.ink)),
                const Spacer(),
                _FloatingToggle(appState),
                IconButton(
                  tooltip: '收藏夹',
                  onPressed: () => Navigator.push(
                      context,
                      motionPageRoute<void>(
                        context,
                        builder: (_) => MobileFavorites(appState.chatStore),
                      )),
                  icon: Icon(Icons.bookmark_border_rounded, color: context.ink),
                ),
                IconButton(
                  key: const ValueKey('nav-plugins'),
                  tooltip: '插件',
                  onPressed: () => Navigator.push(
                      context,
                      motionPageRoute<void>(
                          context,
                          builder: (_) =>
                              PluginManagerPage(appState: appState))),
                  icon: Icon(Icons.grid_view_outlined, color: context.ink),
                ),
              ],
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: Entrance(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 30, 24, 4),
              child: Text(
                '$greeting，$name',
                style: TextStyle(
                  fontFamily: context.titleFont,
                  fontSize: 30,
                  height: 1.25,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.4,
                  color: context.ink,
                ),
              ),
            ),
          ),
        ),
        if (quickPlugins.isNotEmpty)
          SliverToBoxAdapter(
            child: _QuickPluginRow(appState: appState, plugins: quickPlugins),
          ),
        // 会话列表直接紧接在线状态：不再有快捷按钮和「会话」小标题。
        if (devices.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
              child: Column(
                children: [
                  Text('到设置里配对你的电脑，以后打开就会自动连接',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13.5, color: context.subtle)),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: onOpenSettings,
                    icon: const Icon(Icons.qr_code_scanner, size: 18),
                    label: const Text('去配对'),
                  ),
                ],
              ),
            ),
          )
        else
          SliverList.builder(
            itemCount: devices.length,
            itemBuilder: (context, index) => Entrance(
              delay: Duration(milliseconds: 50 * (index < 6 ? index : 6)),
              child:
                  _ConversationRow(appState: appState, device: devices[index]),
            ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }
}

class _FloatingToggle extends StatefulWidget {
  const _FloatingToggle(this.appState);
  final AppState appState;
  @override
  State<_FloatingToggle> createState() => _FloatingToggleState();
}

class _FloatingToggleState extends State<_FloatingToggle>
    with WidgetsBindingObserver {
  bool _floatingEnabled = false, _awaitingOverlayPermission = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final g = widget.appState.gateway;
    if (!g.isAndroid) return;
    if (_awaitingOverlayPermission) {
      _awaitingOverlayPermission = false;
      if (await g.hasOverlayPermission()) return _toggleFloatingWindow(true);
    }
    final enabled = await g.isFloatingWindowEnabled();
    if (mounted) setState(() => _floatingEnabled = enabled);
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
              content: Text('请在系统页面允许“显示在其他应用上层”，返回后自动开启'),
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

  @override
  Widget build(BuildContext context) => IconButton(
      tooltip: _floatingEnabled ? '关闭悬浮球' : '开启悬浮球',
      isSelected: _floatingEnabled,
      icon: const Icon(Icons.toggle_off_outlined),
      selectedIcon: const Icon(Icons.toggle_on, color: AppColors.success),
      onPressed: () => _toggleFloatingWindow(!_floatingEnabled));
}

class _QuickPluginRow extends StatelessWidget {
  const _QuickPluginRow({required this.appState, required this.plugins});

  final AppState appState;
  final List<PluginDescriptor> plugins;

  IconData _iconOf(String id) => switch (id) {
        'reminders' || 'ai_reminders' => Icons.notifications_active_outlined,
        'schedule' => Icons.calendar_today_outlined,
        'downloads' => Icons.cloud_download_outlined,
        'remote' => Icons.desktop_windows_outlined,
        _ => Icons.widgets_outlined,
      };

  @override
  Widget build(BuildContext context) {
    return Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
        child: LayoutBuilder(
            builder: (context, c) => SizedBox(
                height: 64 + MediaQuery.textScalerOf(context).scale(14),
                child: ListView.builder(
                    scrollDirection: Axis.horizontal,
                    itemExtent: c.maxWidth / 4,
                    itemCount: plugins.length,
                    itemBuilder: (context, i) {
                      final plugin = plugins[i];
                      return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: _QuickPluginCard(
                              icon: _iconOf(plugin.id),
                              label: plugin.name,
                              onTap: () =>
                                  openPlugin(context, appState, plugin.id)));
                    }))));
  }
}

class _QuickPluginCard extends StatelessWidget {
  const _QuickPluginCard({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
        button: true,
        child: MotionPressable(
        scale: 0.94,
        onTap: onTap,
        child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: context.line),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 22, color: context.ink),
                const SizedBox(height: 8),
                Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: context.ink)),
              ],
            ),
          ),
        ));
  }
}

/// 底部固定三项：首页 / AI 助手 / 设置。透明背景、单色线框，用颜色与字重区分选中。
class _BottomBar extends StatelessWidget {
  const _BottomBar({
    required this.index,
    required this.aiLabel,
    required this.onSelect,
  });

  final int index;
  final String aiLabel;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('mobile-bottom-bar'),
      decoration: BoxDecoration(
        color: Colors.transparent,
        border: Border(top: BorderSide(color: context.line, width: 1)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 56,
          child: Row(
            children: [
              Expanded(
                child: _BarItem(
                  key: const ValueKey('nav-home'),
                  icon: Icons.home_outlined,
                  label: '首页',
                  selected: index == 0,
                  onTap: () => onSelect(0),
                ),
              ),
              Expanded(
                child: _BarItem(
                  key: const ValueKey('nav-ai'),
                  icon: Icons.auto_awesome_outlined,
                  label: aiLabel,
                  selected: index == 1,
                  onTap: () => onSelect(1),
                ),
              ),
              Expanded(
                child: _BarItem(
                  key: const ValueKey('nav-settings'),
                  icon: Icons.tune_outlined,
                  label: '设置',
                  selected: index == 2,
                  onTap: () => onSelect(2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BarItem extends StatelessWidget {
  const _BarItem({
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
    // 修复：原来选中只靠颜色深浅 + 字重区分，黑白主题下基本看不出来；现在加一条选中下划线，
    // 选中时图标换成实心版本，再补上读屏语义（按钮 + 是否已选中），色弱/读屏用户也能分清。
    final color = selected ? context.ink : context.subtle;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: MotionPressable(
        scale: 0.94,
        onTap: onTap,
        child: SizedBox.expand(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: 21, color: color),
              const SizedBox(height: 3),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: color,
                  )),
              const SizedBox(height: 2),
              AnimatedContainer(
                duration: motionDurationOf(context),
                curve: motionCurveOf(context),
                width: selected ? 16 : 0,
                height: 2.5,
                decoration: BoxDecoration(
                  color: context.accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ConversationRow extends StatelessWidget {
  const _ConversationRow({required this.appState, required this.device});

  final AppState appState;
  final DiscoveredDevice device;

  String _preview(ChatMessage? m) {
    if (m == null) return '还没有消息';
    return switch (m.kind) {
      ChatKind.text => (m.textContent ?? '').replaceAll('\n', ' '),
      ChatKind.image => '[图片]',
      ChatKind.file => '[文件] ${m.fileName ?? ''}',
    };
  }

  String _time(DateTime t) {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return '${two(t.hour)}:${two(t.minute)}';
    }
    return '${t.month}/${t.day}';
  }

  @override
  Widget build(BuildContext context) {
    final id = device.device.id;
    final messages = appState.chatStore.messagesOf(id);
    final last = messages.isEmpty ? null : messages.last;
    final unread = appState.chatStore.devicesWithUnread.contains(id);
    return InkWell(
      onTap: () => openChat(context, appState, id),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        child: Row(
          children: [
            SizedBox(
              width: 50,
              height: 50,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  DeviceAvatar(
                    size: 50,
                    icon: Icons.computer,
                    bytes: appState.deviceStore.avatarOf(id),
                  ),
                  Positioned(
                    right: -1,
                    bottom: -1,
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: device.online
                            ? AppColors.success
                            : const Color(0xFF8E8E93),
                        border: Border.all(color: context.canvas, width: 2.5),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(device.device.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontFamily: context.titleFont,
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                                color: context.ink)),
                      ),
                      if (last != null)
                        Text(_time(last.timestamp),
                            style:
                                TextStyle(fontSize: 12, color: context.subtle)),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(_preview(last),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style:
                                TextStyle(fontSize: 14, color: context.subtle)),
                      ),
                      if (unread)
                        Container(
                          width: 8,
                          height: 8,
                          margin: const EdgeInsets.only(left: 8),
                          decoration: BoxDecoration(
                              color: context.ink, shape: BoxShape.circle),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
