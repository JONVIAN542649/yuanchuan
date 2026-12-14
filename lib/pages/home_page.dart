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

  @override
  Widget build(BuildContext context) {
    final app = widget.appState;
    final unread = app.chatStore.devicesWithUnread.isNotEmpty;
    // 页面切换：淡入 + 轻微上移（fade-through），旧页同时淡出。
    final body = AnimatedSwitcher(
      duration: const Duration(milliseconds: 340),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position: Tween(begin: const Offset(0, 0.02), end: Offset.zero)
              .animate(animation),
          child: child,
        ),
      ),
      child: KeyedSubtree(key: ValueKey(_index), child: _page()),
    );

    final wide = MediaQuery.sizeOf(context).width >= 760;
    if (wide) {
      return Scaffold(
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
                    Expanded(child: body),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _TopBar(appState: app, title: '原传', showBrand: true),
            Expanded(child: body),
          ],
        ),
      ),
      bottomNavigationBar: DecoratedBox(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: AppColors.line)),
        ),
        child: NavigationBar(
          selectedIndex: _index,
          onDestinationSelected: _select,
          animationDuration: const Duration(milliseconds: 420),
          destinations: [
            for (var i = 0; i < _dests.length; i++)
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: i == 1 && unread,
                  smallSize: 8,
                  child: Icon(_dests[i].icon),
                ),
                selectedIcon: Badge(
                  isLabelVisible: i == 1 && unread,
                  smallSize: 8,
                  child: Icon(_dests[i].selectedIcon),
                ),
                label: _dests[i].label,
              ),
          ],
        ),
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
            duration: const Duration(milliseconds: 260),
            transitionBuilder: (child, animation) =>
                FadeTransition(opacity: animation, child: child),
            child: Text(
              title,
              key: ValueKey(title),
              style: TextStyle(
                fontSize: showBrand ? 19 : 22,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.3,
                color: AppColors.ink,
              ),
            ),
          ),
          const Spacer(),
          if (appState.isDesktop) ...[
            IconButton(
              tooltip: appState.desktopPinned ? '取消置顶' : '窗口置顶',
              onPressed: () => appState.toggleDesktopPinned(),
              isSelected: appState.desktopPinned,
              icon: const Icon(Icons.push_pin_outlined, size: 20),
              selectedIcon: const Icon(Icons.push_pin_rounded,
                  size: 20, color: AppColors.brand),
              color: AppColors.subtle,
            ),
            WindowModeButton(appState: appState, color: AppColors.subtle),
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
      width: 224,
      margin: const EdgeInsets.fromLTRB(12, 12, 0, 12),
      padding: const EdgeInsets.fromLTRB(14, 20, 14, 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              children: [
                BrandMark(size: 38),
                SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('原传',
                          style: TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                              color: AppColors.ink)),
                      SizedBox(height: 2),
                      Text('局域网原文件互传',
                          style: TextStyle(
                              fontSize: 11.5, color: AppColors.subtle)),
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
              color: AppColors.canvas,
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
                        style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink),
                      ),
                      const Text('服务运行中',
                          style: TextStyle(
                              fontSize: 11, color: AppColors.subtle)),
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
    final color = selected ? AppColors.brandDeep : AppColors.subtle;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.brand.withValues(alpha: 0.12)
                : (_hover ? AppColors.canvas : Colors.transparent),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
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
                        color: color)),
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
