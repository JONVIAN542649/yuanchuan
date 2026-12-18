import 'dart:async';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../models/schedule_models.dart';
import '../services/app_state.dart';
import '../services/schedule_import.dart';
import '../services/schedule_store.dart';
import '../theme/app_theme.dart';

/// 课表插件界面。
///
/// 默认视图就是「今天 + 明天」：今天在上、明天接在下面，按时间排序，
/// 下滑即可，不需要再点日期。右上角「本周」是另一个入口，不取代默认视图。
class SchedulePage extends StatefulWidget {
  const SchedulePage({
    required this.appState,
    this.embedded = false,
    this.onClose,
    super.key,
  });

  final AppState appState;

  /// 电脑端内嵌在插件面板里时为 true：不画自己的 AppBar。
  final bool embedded;
  final VoidCallback? onClose;

  @override
  State<SchedulePage> createState() => _SchedulePageState();
}

enum _ScheduleView { today, week }

class _SchedulePageState extends State<SchedulePage> {
  _ScheduleView _view = _ScheduleView.today;
  bool _importing = false;

  AppState get app => widget.appState;
  ScheduleStore get store => app.scheduleStore;

  Future<void> _import() async {
    if (_importing) return;
    setState(() => _importing = true);
    try {
      final items = await app.gateway.pickFiles();
      if (items.isEmpty) return;
      // 只取第一个：课表是一份文件，多选没有意义。
      final text = await readScheduleFile(app.gateway, items.first);
      final result = await store.importText(text);
      if (!mounted) return;
      _toast(result.summary);
      // 导入成功后立刻尝试推给在线设备；离线时保持「待同步」。
      for (final device in app.onlineDevices) {
        unawaited(app.syncScheduleTo(device.device.id));
      }
    } on ScheduleImportException catch (error) {
      if (mounted) _toast('导入失败：${error.message}');
    } on ScheduleImportIoException catch (error) {
      if (mounted) _toast('导入失败：${error.message}');
    } catch (error) {
      if (mounted) _toast('导入失败：$error');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空课表'),
        content: const Text('清空后已配对的设备也会同步成空课表。这个操作不能撤销。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消')),
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('清空')),
        ],
      ),
    );
    if (ok != true) return;
    await store.clear();
    if (!mounted) return;
    _toast('课表已清空');
    for (final device in app.onlineDevices) {
      unawaited(app.syncScheduleTo(device.device.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([store, app]),
      builder: (context, _) {
        final body = _view == _ScheduleView.today ? _todayBody() : _weekBody();
        final content = CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: _syncBanner(context)),
            ...body,
            const SliverToBoxAdapter(child: SizedBox(height: 32)),
          ],
        );
        if (widget.embedded) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(context, embedded: true),
              Expanded(child: content),
            ],
          );
        }
        return Scaffold(
          backgroundColor: context.canvas,
          appBar: AppBar(
            title: const Text('课表'),
            actions: [
              // 「本周」入口和默认「今明」视图并列，不取代默认视图。
              _ViewSwitch(
                view: _view,
                onChanged: (value) => setState(() => _view = value),
              ),
              const SizedBox(width: 4),
              ..._actions(context),
            ],
          ),
          body: SafeArea(child: content),
        );
      },
    );
  }

  List<Widget> _actions(BuildContext context) => [
        IconButton(
          tooltip: '导入课表',
          onPressed: _importing ? null : _import,
          icon: _importing
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.file_upload_outlined),
        ),
        if (!store.isEmpty)
          IconButton(
            tooltip: '清空课表',
            onPressed: _confirmClear,
            icon: const Icon(Icons.delete_outline_rounded),
          ),
      ];

  Widget _header(BuildContext context, {required bool embedded}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
      child: Row(
        children: [
          Text('课表',
              style: TextStyle(
                fontFamily: context.titleFont,
                fontSize: 21,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.2,
                color: context.ink,
              )),
          const Spacer(),
          _ViewSwitch(
            view: _view,
            onChanged: (value) => setState(() => _view = value),
          ),
          if (embedded) ...[
            const SizedBox(width: 4),
            IconButton(
              tooltip: '导入课表',
              onPressed: _importing ? null : _import,
              icon: const Icon(Icons.file_upload_outlined),
            ),
            if (!store.isEmpty)
              IconButton(
                tooltip: '清空课表',
                onPressed: _confirmClear,
                icon: const Icon(Icons.delete_outline_rounded),
              ),
            if (widget.onClose != null)
              IconButton(
                tooltip: '关闭',
                onPressed: widget.onClose,
                icon: const Icon(Icons.close_rounded),
              ),
          ],
        ],
      ),
    );
  }

  /// 同步状态条：对端离线明确写「待同步」，正在同步显示转圈。
  Widget _syncBanner(BuildContext context) {
    final devices = app.devices;
    // 从没导入过课表（也没有过清空记录）时没什么可同步的，不显示状态条。
    if (devices.isEmpty || (store.revision.isEmpty && store.isEmpty)) {
      return const SizedBox.shrink();
    }
    final rows = <Widget>[];
    for (final device in devices) {
      final id = device.device.id;
      final syncing = store.isSyncing(id);
      final synced = store.isSyncedWith(id);
      final String text;
      final IconData icon;
      if (syncing) {
        text = '正在同步到 ${device.device.name}';
        icon = Icons.sync_rounded;
      } else if (!device.online) {
        text = '${device.device.name} 离线，课表待同步';
        icon = Icons.cloud_off_rounded;
      } else if (synced) {
        text = '已同步到 ${device.device.name}';
        icon = Icons.cloud_done_rounded;
      } else {
        text = '${device.device.name} 待同步';
        icon = Icons.sync_problem_rounded;
      }
      rows.add(Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(
          children: [
            if (syncing)
              const SizedBox.square(
                dimension: 13,
                child: CircularProgressIndicator(strokeWidth: 1.6),
              )
            else
              Icon(icon, size: 13, color: context.subtle),
            const SizedBox(width: 6),
            Expanded(
              child: Text(text,
                  style: TextStyle(fontSize: 12, color: context.subtle)),
            ),
            if (!syncing && device.online && !synced)
              Pressable(
                scale: 0.94,
                onTap: () => unawaited(app.syncScheduleTo(id)),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  child: Text('立即同步',
                      style: TextStyle(fontSize: 12, color: context.accent)),
                ),
              ),
          ],
        ),
      ));
    }
    final note = store.lastMergeNote;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ...rows,
          if (note != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(note,
                  style: TextStyle(fontSize: 11.5, color: context.subtle)),
            ),
        ],
      ),
    );
  }

  List<Widget> _todayBody() {
    final now = DateTime.now();
    final upcoming = store.upcoming(now);
    return [
      _daySection(context, '今天', upcoming.today, empty: '今天无课'),
      _daySection(context, '明天', upcoming.tomorrow, empty: '明天无课'),
    ];
  }

  Widget _daySection(
    BuildContext context,
    String title,
    List<ScheduleCourse> courses, {
    required String empty,
  }) {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: TextStyle(
                  fontFamily: context.titleFont,
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: context.ink,
                )),
            const SizedBox(height: 8),
            if (courses.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(empty,
                    style: TextStyle(fontSize: 14, color: context.subtle)),
              )
            else
              for (final course in courses) _CourseCard(course: course),
          ],
        ),
      ),
    );
  }

  List<Widget> _weekBody() {
    final week = store.thisWeek;
    if (week.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
            child: Text('还没有课表，点右上角导入一份 CSV',
                style: TextStyle(fontSize: 14, color: context.subtle)),
          ),
        ),
      ];
    }
    final byDay = <int, List<ScheduleCourse>>{};
    for (final course in week) {
      byDay.putIfAbsent(course.weekday, () => []).add(course);
    }
    return [
      for (var weekday = 1; weekday <= 7; weekday++)
        if (byDay[weekday] case final courses?)
          _daySection(context, weekdayNames[weekday - 1], courses, empty: ''),
    ];
  }
}

class _ViewSwitch extends StatelessWidget {
  const _ViewSwitch({required this.view, required this.onChanged});

  final _ScheduleView view;
  final ValueChanged<_ScheduleView> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget tab(String label, _ScheduleView value) {
      final selected = view == value;
      return Pressable(
        scale: 0.94,
        onTap: () => onChanged(value),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? context.chip : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
            border:
                Border.all(color: selected ? Colors.transparent : context.line),
          ),
          child: Text(label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? context.ink : context.subtle,
              )),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        tab('今明', _ScheduleView.today),
        const SizedBox(width: 6),
        tab('本周', _ScheduleView.week),
      ],
    );
  }
}

class _CourseCard extends StatelessWidget {
  const _CourseCard({required this.course});

  final ScheduleCourse course;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.line),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 左侧时间轴：一眼看出几点上课。
          SizedBox(
            width: 52,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(formatMinutes(course.start),
                    style: TextStyle(
                      fontFamily: context.titleFont,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: context.ink,
                    )),
                const SizedBox(height: 2),
                Text(formatMinutes(course.end),
                    style: TextStyle(fontSize: 12, color: context.subtle)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Container(width: 1, height: 38, color: context.line),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(course.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                      color: context.ink,
                    )),
                if (course.room.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(course.room,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: context.subtle)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
