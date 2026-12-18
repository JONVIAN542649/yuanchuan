import 'dart:async';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../reminders/page.dart';
import '../services/app_state.dart';
import '../theme/app_theme.dart';
import 'schedule_page.dart';

/// 打开某个插件（两端共用的手机端入口）。
Future<void> openPlugin(
  BuildContext context,
  AppState appState,
  String pluginId,
) {
  if (pluginId == 'reminders' || pluginId == 'ai_reminders') {
    return Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ReminderPage(
        store: appState.aiReminderStore,
      ),
    ));
  }
  if (pluginId != 'schedule') return Future<void>.value();
  return Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => SchedulePage(appState: appState),
  ));
}

/// 手机端插件管理页：添加 / 移除、排序、选择是否显示在首页。
///
/// 「隐藏」不是卸载：从首页拿掉后插件数据（课表）原样保留，
/// 重新打开「显示在首页」就回来了。
class PluginManagerPage extends StatelessWidget {
  const PluginManagerPage({
    required this.appState,
    this.embedded = false,
    super.key,
  });

  final AppState appState;

  /// 手机底栏「插件」标签页内嵌时为 true：不画自己的 AppBar。
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    if (embedded) {
      return SafeArea(
        top: false,
        child: PluginManagerList(appState: appState, embeddedHeader: true),
      );
    }
    return Scaffold(
      backgroundColor: context.canvas,
      appBar: AppBar(title: const Text('插件'), centerTitle: true),
      body: SafeArea(child: PluginManagerList(appState: appState)),
    );
  }
}

/// 插件管理列表本体：手机上内嵌于底栏「插件」页，电脑上内嵌于左栏「插件」面板。
class PluginManagerList extends StatelessWidget {
  const PluginManagerList({
    required this.appState,
    this.desktop = false,
    this.embeddedHeader = false,
    this.onOpenPlugin,
    super.key,
  });

  final AppState appState;

  /// 电脑端：显示在左栏的文案，列表样式略有不同。
  final bool desktop;

  /// 手机端内嵌标签页：顶部自己画一行大标题（没有 AppBar）。
  final bool embeddedHeader;

  /// 点击已添加插件卡片时的打开回调（桌面切到插件面板；手机默认 push 打开）。
  final void Function(String pluginId)? onOpenPlugin;

  @override
  Widget build(BuildContext context) {
    final registry = appState.pluginRegistry;
    final shownWhere = desktop ? '显示在左栏' : '显示在首页';
    return ListenableBuilder(
      listenable: registry,
      builder: (context, _) {
        final added = registry.addedIds;
        final available = registry.addablePlugins;
        return ListView(
          padding: EdgeInsets.fromLTRB(16, embeddedHeader ? 8 : 12, 16, 32),
          children: [
            if (embeddedHeader)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 14, 4, 12),
                child: Text('插件',
                    style: TextStyle(
                      fontFamily: context.titleFont,
                      fontSize: 24,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.3,
                      color: context.ink,
                    )),
              ),
            if (added.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 12, 4, 16),
                child: Text(
                  desktop
                      ? '还没有添加插件。添加后会出现在左栏「插件」下面。'
                      : '还没有添加插件。添加后会出现在首页「插件」下面。',
                  style: TextStyle(fontSize: 13.5, color: context.subtle),
                ),
              )
            else
              ReorderableListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                itemCount: added.length,
                // onReorderItem 给的新下标已经把「移除原项」算进去了，
                // 直接交给 registry.reorder。
                onReorderItem: (from, to) =>
                    unawaited(registry.reorder(from, to)),
                itemBuilder: (context, index) {
                  final id = added[index];
                  final plugin = registry.descriptorOf(id);
                  if (plugin == null) {
                    return SizedBox.shrink(key: ValueKey('plugin-missing-$id'));
                  }
                  final shown = registry.isShown(id);
                  return Container(
                    key: ValueKey('plugin-$id'),
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      color: context.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: context.line),
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () {
                          if (onOpenPlugin != null) {
                            onOpenPlugin!(id);
                          } else {
                            unawaited(openPlugin(context, appState, id));
                          }
                        },
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
                          child: Row(
                            children: [
                              ReorderableDragStartListener(
                                index: index,
                                child: Tooltip(
                                  message: '拖动排序',
                                  waitDuration:
                                      const Duration(milliseconds: 500),
                                  child: Icon(Icons.drag_indicator_rounded,
                                      size: 18, color: context.subtle),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(plugin.name,
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600,
                                          color: context.ink,
                                        )),
                                    const SizedBox(height: 2),
                                    Text(
                                        shown
                                            ? shownWhere
                                            : (desktop ? '已隐藏到「更多」' : '仅在插件页'),
                                        style: TextStyle(
                                            fontSize: 12,
                                            color: context.subtle)),
                                  ],
                                ),
                              ),
                              if (desktop) ...[
                                IconButton(
                                  tooltip: '上移',
                                  onPressed: index == 0
                                      ? null
                                      : () => unawaited(
                                          registry.reorder(index, index - 1)),
                                  icon: const Icon(
                                      Icons.keyboard_arrow_up_rounded,
                                      size: 20),
                                ),
                                IconButton(
                                  tooltip: '下移',
                                  onPressed: index == added.length - 1
                                      ? null
                                      : () => unawaited(
                                          registry.reorder(index, index + 1)),
                                  icon: const Icon(
                                      Icons.keyboard_arrow_down_rounded,
                                      size: 20),
                                ),
                              ],
                              IconButton(
                                key: ValueKey('plugin-eye-$id'),
                                tooltip: shown
                                    ? (desktop ? '隐藏到「更多」' : '隐藏到插件页')
                                    : shownWhere,
                                onPressed: () =>
                                    unawaited(registry.setShown(id, !shown)),
                                icon: Icon(
                                  shown
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                  size: 20,
                                  color: shown ? context.ink : context.subtle,
                                ),
                              ),
                              IconButton(
                                tooltip: desktop ? '移除插件' : '移除',
                                onPressed: () async {
                                  await registry.remove(id);
                                },
                                icon: Icon(
                                  desktop
                                      ? Icons.delete_outline_rounded
                                      : Icons.remove_circle_outline,
                                  size: 20,
                                  color: context.subtle,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            if (available.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
                child: Text('可添加',
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.5,
                        color: context.subtle)),
              ),
              for (final plugin in available)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Material(
                    color: context.surface,
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: context.line),
                    ),
                    child: ListTile(
                      leading: Icon(_pluginIcon(plugin.id),
                          size: 20, color: context.ink),
                      title: Text(plugin.name,
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: context.ink)),
                      trailing:
                          Icon(Icons.add_rounded, size: 20, color: context.ink),
                      onTap: () => unawaited(registry.add(plugin.id)),
                    ),
                  ),
                ),
            ],
            const SizedBox(height: 20),
            Text(
              desktop
                  ? '隐藏（移进「更多」）只会把插件从左栏拿掉，插件数据保留，已设待办仍有效；随时可以从左栏「更多」打开。'
                  : '隐藏只会把插件从首页拿掉，插件数据保留，已设待办仍有效。',
              style: TextStyle(fontSize: 12, color: context.subtle),
            ),
          ],
        );
      },
    );
  }
}

IconData _pluginIcon(String id) => switch (id) {
      'reminders' || 'ai_reminders' => Icons.notifications_active_outlined,
      'schedule' => Icons.calendar_today_outlined,
      _ => Icons.widgets_outlined,
    };
