import 'dart:ui' as ui;

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../services/app_state.dart';
import '../theme/app_theme.dart';
import 'chat_page.dart';
import 'devices_page.dart';
import 'settings_page.dart';
import 'update_page.dart';
import 'window_mode_menu.dart';

class HomePage extends StatefulWidget {
  const HomePage({required this.appState, super.key});

  final AppState appState;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _Dest {
  const _Dest(this.icon, this.selectedIcon, this.label);
  final IconData icon;
  final IconData selectedIcon;
  final String label;
}

const _dests = [
  _Dest(Icons.devices_other_outlined, Icons.devices_other_rounded, '设备'),
  _Dest(Icons.chat_bubble_outline_rounded, Icons.chat_bubble_rounded, '聊天'),
  _Dest(Icons.tune_outlined, Icons.tune_rounded, '设置'),
];

class _HomePageState extends State<HomePage> {
  var _index = 0;
  bool _updateShown = false;

  @override
  void initState() {
    super.initState();
    widget.appState.onUpdateAvailable = (release) {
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
    widget.appState.onUpdateAvailable = null;
    super.dispose();
  }

  void _select(int index) {
    if (index == _index) return;
    setState(() => _index = index);
  }

  Widget _page() {
    final app = widget.appState;
    return switch (_index) {
      0 => DevicesPage(appState: app),
      1 => ChatPage(appState: app),
      _ => SettingsPage(appState: app),
    };
  }

  /// 页面切换：新页从轻微模糊 + 缩小中清晰浮现，旧页快速淡出。
  Widget _switcher() {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 460),
      reverseDuration: const Duration(milliseconds: 180),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, animation) => AnimatedBuilder(
        animation: animation,
        child: child,
        builder: (context, child) {
          final t = animation.value.clamp(0.0, 1.0);
          final blur = (1 - t) * 12;
          Widget result = Transform.scale(scale: 0.96 + 0.04 * t, child: child);
          if (blur > 0.2) {
            result = ImageFiltered(
              imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
              child: result,
            );
          }
          return Opacity(opacity: t, child: result);
        },
      ),
      child: KeyedSubtree(key: ValueKey(_index), child: _page()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.appState;
    final unread = app.chatStore.devicesWithUnread.isNotEmpty;
    final wide = MediaQuery.sizeOf(context).width >= 760;
    if (wide) {
      return Scaffold(
        backgroundColor: context.canvas,
        body: SafeArea(
          child: Row(
            children: [
              _Sidebar(
                appState: app,
                index: _index,
                unread: unread,
                onSelect: _select,
              ),
              Expanded(
                child: Column(
                  children: [
                    _TopBar(
                      appState: app,
                      title: _dests[_index].label,
                      showBrand: false,
                    ),
                    Expanded(child: _switcher()),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: context.canvas,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _TopBar(appState: app, title: '原传', showBrand: true),
            Expanded(child: _switcher()),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 12),
          child: _PillNav(index: _index, unread: unread, onSelect: _select),
        ),
      ),
    );
  }
}

/// 悬浮胶囊导航：毛玻璃底 + 弹簧滑动的选中块。
class _PillNav extends StatelessWidget {
  const _PillNav({
    required this.index,
    required this.unread,
    required this.onSelect,
  });

  final int index;
  final bool unread;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(32);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: context.isDark ? 0.55 : 0.08),
            blurRadius: 30,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Container(
            height: 64,
            decoration: BoxDecoration(
              color: context.surface.withValues(alpha: 0.88),
              borderRadius: radius,
              border: Border.all(color: context.line),
            ),
            padding: const EdgeInsets.all(6),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth / _dests.length;
                return Stack(
                  children: [
                    AnimatedPositioned(
                      duration: const Duration(milliseconds: 560),
                      curve: Curves.easeOutBack,
                      left: index * width,
                      top: 0,
                      bottom: 0,
                      width: width,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(colors: [
                            AppColors.brand.withValues(alpha: 0.22),
                            AppColors.accent.withValues(alpha: 0.18),
                          ]),
                          borderRadius: BorderRadius.circular(26),
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        for (var i = 0; i < _dests.length; i++)
                          SizedBox(
                            width: width,
                            child: Pressable(
                              scale: 0.86,
                              onTap: () => onSelect(i),
                              child: _NavItem(
                                dest: _dests[i],
                                selected: i == index,
                                badge: i == 1 && unread,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.dest,
    required this.selected,
    required this.badge,
  });

  final _Dest dest;
  final bool selected;
  final bool badge;

  @override
  Widget build(BuildContext context) {
    final color =
        selected ? Theme.of(context).colorScheme.primary : context.subtle;
    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Badge(
            isLabelVisible: badge,
            smallSize: 8,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 260),
              transitionBuilder: (child, animation) => ScaleTransition(
                scale: CurvedAnimation(
                    parent: animation, curve: Curves.easeOutBack),
                child: child,
              ),
              child: Icon(
                selected ? dest.selectedIcon : dest.icon,
                key: ValueKey(selected),
                size: 22,
                color: color,
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 360),
            curve: Curves.easeOutCubic,
            child: selected
                ? Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Text(dest.label,
                        style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: color)),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.appState,
    required this.title,
    required this.showBrand,
  });

  final AppState appState;
  final String title;
  final bool showBrand;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 12, 6),
      child: Row(
        children: [
          if (showBrand) ...[
            const BrandMark(size: 30),
            const SizedBox(width: 10),
          ],
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 320),
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: Tween(
                        begin: const Offset(0, 0.4), end: Offset.zero)
                    .animate(CurvedAnimation(
                        parent: animation, curve: Curves.easeOutCubic)),
                child: child,
              ),
            ),
            child: Text(
              title,
              key: ValueKey(title),
              style: TextStyle(
                fontSize: showBrand ? 20 : 24,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.3,
                color: context.ink,
              ),
            ),
          ),
          const Spacer(),
          if (appState.isDesktop) ...[
            IconButton(
              tooltip: appState.desktopPinned ? '取消置顶' : '窗口置顶',
              onPressed: () => appState.toggleDesktopPinned(),
              isSelected: appState.desktopPinned,
              icon: Icon(Icons.push_pin_outlined,
                  size: 20, color: context.subtle),
              selectedIcon: Icon(Icons.push_pin_rounded,
                  size: 20, color: Theme.of(context).colorScheme.primary),
            ),
            WindowModeButton(appState: appState, color: context.subtle),
          ],
        ],
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.appState,
    required this.index,
    required this.unread,
    required this.onSelect,
  });

  final AppState appState;
  final int index;
  final bool unread;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 228,
      margin: const EdgeInsets.fromLTRB(12, 12, 0, 12),
      padding: const EdgeInsets.fromLTRB(14, 20, 14, 16),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: context.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              children: [
                const BrandMark(size: 38),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('原传',
                          style: TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                              color: context.ink)),
                      const SizedBox(height: 2),
                      Text('局域网原文件互传',
                          style: TextStyle(
                              fontSize: 11.5, color: context.subtle)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 28),
          for (var i = 0; i < _dests.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: _SideItem(
                dest: _dests[i],
                selected: i == index,
                badge: i == 1 && unread,
                onTap: () => onSelect(i),
              ),
            ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: context.canvas,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              children: [
                const _PulseDot(),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        appState.identityService.identity.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: context.ink),
                      ),
                      Text('服务运行中',
                          style: TextStyle(
                              fontSize: 11, color: context.subtle)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SideItem extends StatefulWidget {
  const _SideItem({
    required this.dest,
    required this.selected,
    required this.badge,
    required this.onTap,
  });

  final _Dest dest;
  final bool selected;
  final bool badge;
  final VoidCallback onTap;

  @override
  State<_SideItem> createState() => _SideItemState();
}

class _SideItemState extends State<_SideItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    final primary = Theme.of(context).colorScheme.primary;
    final color = selected ? primary : context.subtle;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Pressable(
        scale: 0.96,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: selected
                ? primary.withValues(alpha: 0.14)
                : (_hover ? context.canvas : Colors.transparent),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                child: Icon(
                  selected ? widget.dest.selectedIcon : widget.dest.icon,
                  key: ValueKey(selected),
                  size: 21,
                  color: color,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(widget.dest.label,
                    style: TextStyle(
                        fontSize: 14.5,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500,
                        color: selected ? primary : context.ink)),
              ),
              if (widget.badge)
                Container(
                  width: 8,
                  height: 8,
                  decoration: const BoxDecoration(
                    color: Color(0xFFE5484D),
                    shape: BoxShape.circle,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 在线状态呼吸点。
class _PulseDot extends StatefulWidget {
  const _PulseDot();

  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 14,
      height: 14,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _controller.value;
          return Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: 6 + 8 * t,
                height: 6 + 8 * t,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppColors.success.withValues(alpha: 0.35 * (1 - t)),
                ),
              ),
              Container(
                width: 7,
                height: 7,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppColors.success,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
