// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../models/chat_models.dart';
import '../models/transfer_models.dart';
import '../services/app_state.dart';
import '../services/plugin_registry.dart';
import '../theme/app_theme.dart';
import 'ai_assistant_page.dart';
import 'devices_page.dart' show openChat;
import '../services/update_service.dart';
import 'settings_page.dart';
import 'mobile_library.dart';
import 'plugin_manager_page.dart';
import 'update_page.dart';

/// 手机主页：原传标识 + 问候 + 在线状态 + 会话列表 + 插件区，底部两个入口。
///
/// 本轮改动：
/// - 去掉「照片 / 文件 / 最新」三颗快捷按钮和「会话」字样，会话列表直接接在
///   在线状态下面（发送能力仍在聊天页里，没删）。
/// - 新增居中的小号「插件」分隔标题与插件行，底部固定「首页 / 插件」。
/// - 首页不再展示密码箱（锁头）入口；模块本身保留，设置里仍可进入。
class MobileHome extends StatefulWidget {
  const MobileHome({required this.appState, super.key});

  final AppState appState;

  @override
  State<MobileHome> createState() => _MobileHomeState();
}

class _MobileHomeState extends State<MobileHome> {
  AppState get appState => widget.appState;
  bool _updateShown = false;

  /// 0 = 首页，1 = 插件。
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
      showDialog<bool>(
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

  void _openSettings(BuildContext context) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(title: const Text('设置'), centerTitle: true),
        body: SettingsPage(appState: appState),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge(
          [appState, appState.chatStore, appState.pluginRegistry, appState.anyConfig]),
      builder: (context, _) {
        return Scaffold(
          backgroundColor: context.canvas,
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                Expanded(
                  child: IndexedStack(
                    index: _tab,
                    children: [
                      _HomeTab(
                        appState: appState,
                        greeting: _greeting(),
                        onOpenSettings: () => _openSettings(context),
                      ),
                      AiAssistantPage(appState: appState, embedded: true),
                      PluginManagerPage(appState: appState, embedded: true),
                    ],
                  ),
                ),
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
    final online = devices.where((d) => d.online).toList();
    final name = appState.identityService.identity.name;
    final allPlugins = appState.pluginRegistry.visiblePlugins;
    // T41 修复：课表/待办从下面纵向插件列表里挪出来，放进聊天列表头像上方那一条
    // 可横向滑动的栏里；其余插件（网盘下载/远程桌面等）还留在下面的纵向列表。
    // 显隐状态还是同一套 pluginRegistry（插件管理页的眼睛按钮管的那套），只是渲染位置变了。
    bool isQuick(PluginDescriptor p) =>
        p.id == 'schedule' || p.id == 'reminders' || p.id == 'ai_reminders';
    final quickPlugins = allPlugins.where(isQuick).toList();
    final listPlugins = allPlugins.where((p) => !isQuick(p)).toList();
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
                MobileUpdateButton(beforeInstall: appState.flushPending),
                IconButton(
                  tooltip: '收藏夹',
                  onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => MobileFavorites(appState.chatStore),
                      )),
                  icon: Icon(Icons.bookmark_border_rounded, color: context.ink),
                ),
                IconButton(
                  tooltip: '设置',
                  onPressed: onOpenSettings,
                  icon: Icon(Icons.tune_rounded, color: context.ink),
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
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 2, 24, 14),
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color:
                        online.isNotEmpty ? AppColors.success : context.subtle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    devices.isEmpty
                        ? '还没有配对设备'
                        : online.isEmpty
                            ? '设备都不在线，消息会在上线后送达'
                            // 修复：设备一多，名字用顿号全拼在一起会挤成好几行；
                            // 超过 2 台就只报第一个名字 + "等 N 台"，保持一行。
                            : online.length <= 2
                                ? '${online.map((d) => d.device.name).join('、')} 在线'
                                : '${online.first.device.name} 等 ${online.length} 台在线',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13.5, color: context.subtle),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (quickPlugins.isNotEmpty)
          SliverToBoxAdapter(
            child:
                _QuickPluginRow(appState: appState, plugins: quickPlugins),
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
        // 其余插件区：没选任何插件时整块不出现，不留空白卡片或假占位。
        if (listPlugins.isNotEmpty) ...[
          const SliverToBoxAdapter(child: _PluginDivider()),
          SliverList.builder(
            itemCount: listPlugins.length,
            itemBuilder: (context, index) {
              final plugin = listPlugins[index];
              return _PluginRow(
                plugin: plugin,
                onTap: () => openPlugin(context, appState, plugin.id),
              );
            },
          ),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }
}

/// 居中的小号「插件」标题，两侧各一条短浅灰细线。
class _PluginDivider extends StatelessWidget {
  const _PluginDivider();

  @override
  Widget build(BuildContext context) {
    // T41 修复：按用户原话"删掉中间那个插件分组标题二字"，只留一条细线分隔，
    // 不再写"插件"这两个字。
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 26, 24, 6),
      child: Container(height: 1, color: context.line),
    );
  }
}

/// 插件行：一行一个，只有名字，没有副标题或说明。
class _PluginRow extends StatelessWidget {
  const _PluginRow({required this.plugin, required this.onTap});

  final PluginDescriptor plugin;
  final VoidCallback onTap;

  IconData get _icon => switch (plugin.id) {
        'reminders' || 'ai_reminders' => Icons.notifications_active_outlined,
        'schedule' => Icons.calendar_today_outlined,
        'downloads' => Icons.cloud_download_outlined,
        'remote' => Icons.desktop_windows_outlined,
        _ => Icons.widgets_outlined,
      };

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 13, 20, 13),
        child: Row(
          children: [
            Icon(_icon, size: 19, color: context.ink),
            const SizedBox(width: 14),
            Expanded(
              child: Text(plugin.name,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                    color: context.ink,
                  )),
            ),
            Icon(Icons.chevron_right_rounded, size: 20, color: context.subtle),
          ],
        ),
      ),
    );
  }
}

/// T41 新增：聊天列表头像上方、可横向滑动的快捷栏，目前放课表和待办。
/// 内容跟插件管理页的显隐状态走同一套数据，眼睛按钮关掉哪个，这里就少一张卡片。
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
    return SizedBox(
      height: 86,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
        children: [
          for (final plugin in plugins)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: _QuickPluginCard(
                icon: _iconOf(plugin.id),
                label: plugin.name,
                onTap: () => openPlugin(context, appState, plugin.id),
              ),
            ),
        ],
      ),
    );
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
    return Semantics(button:true,child:Pressable(
      scale: 0.94,
      onTap: onTap,
      child: Container(
        width: 84,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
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

/// 底部固定三项：首页 / AI 助手 / 插件。透明背景、单色线框，用颜色与字重区分选中。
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
                  activeIcon: Icons.home_rounded,
                  label: '首页',
                  selected: index == 0,
                  onTap: () => onSelect(0),
                ),
              ),
              Expanded(
                child: _BarItem(
                  key: const ValueKey('nav-ai'),
                  icon: Icons.auto_awesome_outlined,
                  activeIcon: Icons.auto_awesome_rounded,
                  label: aiLabel,
                  selected: index == 1,
                  onTap: () => onSelect(1),
                ),
              ),
              Expanded(
                child: _BarItem(
                  key: const ValueKey('nav-plugins'),
                  icon: Icons.grid_view_outlined,
                  activeIcon: Icons.grid_view_rounded,
                  label: '插件',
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
    this.activeIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final IconData? activeIcon;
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
      child: Pressable(
        scale: 0.94,
        onTap: onTap,
        child: SizedBox.expand(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(selected ? (activeIcon ?? icon) : icon, size: 21, color: color),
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
                duration: const Duration(milliseconds: 160),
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
