import 'dart:async';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/schedule_models.dart';
import 'dart:io';
import '../services/app_state.dart';
import '../services/schedule_import.dart';
import '../services/schedule_store.dart';
import '../theme/app_theme.dart';
import 'edu_webview_import_page.dart';

/// 课表插件界面。
///
/// 默认视图是「本周」（见 _view 初始值），按天分组展示本周课程；
/// P2-3 修复：注释原来还写着旧版「今天+明天」默认视图，和实际代码矛盾，已更正说明。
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

// T46 修复：按用户原话"去掉今明入口，只保留周视图"，_ScheduleView 这个今明/本周的
// 切换枚举和 _ViewSwitch 整个都不需要了。

enum _ScheduleTab { courses, exams, grades }

class _SchedulePageState extends State<SchedulePage> {
  _ScheduleTab _tab = _ScheduleTab.courses;
  int? _selectedWeek;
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
      setState(() => _selectedWeek = null);
      _toast(app.devices.any((d) => !d.online)
          ? '${result.summary} · 离线设备待同步'
          : result.summary);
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

  Timer? _roll;
  List<String> _events = [];
  @override
  void initState() {
    super.initState();
    _scheduleRefresh();
  }

  void _scheduleRefresh() {
    final now = DateTime.now();
    final next = DateTime(now.year, now.month,
        now.day + (now.hour >= 20 ? 1 : 0), now.hour >= 20 ? 0 : 20);
    _roll = Timer(next.difference(now), () {
      if (mounted) {
        setState(() {});
        _scheduleRefresh();
      }
    });
  }

  @override
  void dispose() {
    _roll?.cancel();
    super.dispose();
  }

  Future<void> _calendar() async {
    try {
      final data = await const MethodChannel('local_file_drop/system')
          .invokeListMethod<String>('calendarWeek');
      if (!mounted) return;
      setState(() => _events = data ?? []);
      if (_events.isEmpty) _toast('本周日历暂无日程');
    } on PlatformException catch (e) {
      if (mounted) _toast(e.message ?? '日历不可用');
    }
  }

  Future<void> _showEduImportGuide() async {
    await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => SafeArea(
            child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('导入课表', style: Theme.of(ctx).textTheme.titleLarge),
                      const SizedBox(height: 8),
                      const Text('河工大 · 正方教务 V-9.0，登录后打开课表、考试或成绩页面。'),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                          icon: const Icon(Icons.school_outlined),
                          label: const Text('打开内置教务窗口'),
                          onPressed: () {
                            Navigator.pop(ctx);
                            Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                    builder: (_) =>
                                        EduWebViewImportPage(appState: app)));
                          }),
                      OutlinedButton(
                          onPressed: () {
                            Navigator.pop(ctx);
                            _import();
                          },
                          child: const Text('选择本地文件（JSON / CSV / XLSX）')),
                      if (Platform.isAndroid)
                        TextButton(
                            onPressed: () {
                              Navigator.pop(ctx);
                              _calendar();
                            },
                            child: const Text('只读本周系统日历 · 仅本机显示')),
                    ]))));
  }

  Future<void> _editPeriods() async {
    final rows = store.periods.toList();
    await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (c) => StatefulBuilder(builder: (ctx, redraw) {
              Future<void> change(int i, bool start) async {
                final row = rows[i];
                final t = start ? row.$1 : row.$2;
                final v = await showTimePicker(
                    context: ctx,
                    initialTime: TimeOfDay(hour: t ~/ 60 % 24, minute: t % 60));
                if (v == null || !ctx.mounted) return;
                final m = v.hour * 60 + v.minute;
                redraw(() => rows[i] = start ? (m, row.$2) : (row.$1, m));
              }

              return SafeArea(
                  child: SizedBox(
                      height: MediaQuery.sizeOf(ctx).height * .75,
                      child: Column(children: [
                        ListTile(
                            title: const Text('作息时间表'),
                            trailing: TextButton(
                                onPressed: ScheduleStore.validPeriods(rows)
                                    ? () async {
                                        await store.setPeriods(rows);
                                        if (ctx.mounted) Navigator.pop(ctx);
                                      }
                                    : null,
                                child: const Text('保存'))),
                        if (!ScheduleStore.validPeriods(rows))
                          const Text('时间应按先后排列，不能重叠'),
                        Expanded(
                            child: ListView(children: [
                          for (var i = 0; i < rows.length; i++)
                            Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceEvenly,
                                children: [
                                  Text('第 ${i + 1} 节'),
                                  TextButton(
                                      onPressed: () => change(i, true),
                                      child: Text(formatMinutes(rows[i].$1))),
                                  const Text('–'),
                                  TextButton(
                                      onPressed: () => change(i, false),
                                      child: Text(formatMinutes(rows[i].$2))),
                                  IconButton(
                                      tooltip: '删除节次',
                                      onPressed: rows.length > 1
                                          ? () => redraw(() => rows.removeAt(i))
                                          : null,
                                      icon: const Icon(
                                          Icons.remove_circle_outline))
                                ]),
                          TextButton(
                              onPressed: rows.last.$2 < 1385
                                  ? () => redraw(() => rows.add(
                                      (rows.last.$2 + 5, rows.last.$2 + 50)))
                                  : null,
                              child: const Text('添加节次'))
                        ]))
                      ])));
            }));
  }

  Future<void> _chooseWeek(int week, int count) async {
    final v = await showModalBottomSheet<int>(
        context: context,
        builder: (ctx) => SafeArea(
                child: ListView(children: [
              for (int i = 1; i <= count; i++)
                ListTile(
                    selected: i == week,
                    title: Text('第 $i 周'),
                    onTap: () => Navigator.pop(ctx, i))
            ])));
    if (mounted && v != null) setState(() => _selectedWeek = v);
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
        final body = switch (_tab) {
          _ScheduleTab.courses => _weekBody(),
          _ScheduleTab.exams => _examsBody(),
          _ScheduleTab.grades => _gradesBody(),
        };
        final content = CustomScrollView(
          slivers: [
            if (_tab == _ScheduleTab.courses && _events.isNotEmpty)
              SliverToBoxAdapter(
                  child: ExpansionTile(
                      title: const Text('本周系统日历 · 仅本机'),
                      children: [
                    for (final e in _events) ListTile(title: Text(e))
                  ])),
            // T45 修复：用户原话"课表同步去掉就行，这个不用提醒"——去掉这行状态条。
            ...body,
            if (_tab != _ScheduleTab.courses)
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
            titleSpacing: 0,
            title: _tabBar(context),
            actions: [
              ..._actions(context),
            ],
          ),
          body: SafeArea(child: content),
        );
      },
    );
  }

  Widget _tabBar(BuildContext context) {
    Widget tab(String label, _ScheduleTab value) {
      final selected = _tab == value;
      return Semantics(
          button: true,
          selected: selected,
          child: Pressable(
            scale: 0.95,
            onTap: () => setState(() => _tab = value),
            // 修复：原来 14/6 内边距点击区域约 30dp 高，加 ConstrainedBox 兜底最小 44dp。
            child: Container(
              alignment: Alignment.center,
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: selected ? context.chip : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: selected ? Colors.transparent : context.line),
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? context.ink : context.subtle,
                ),
              ),
            ),
          ));
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          tab('课表', _ScheduleTab.courses),
          const SizedBox(width: 6),
          tab('考试', _ScheduleTab.exams),
          const SizedBox(width: 6),
          tab('成绩', _ScheduleTab.grades),
        ],
      ),
    );
  }

  List<Widget> _actions(BuildContext context) => [
        PopupMenuButton<int>(
            tooltip: '更多',
            enabled: !_importing,
            onSelected: (v) {
              if (v == 0) {
                _showEduImportGuide();
              } else if (v == 1) {
                _editPeriods();
              } else {
                _confirmClear();
              }
            },
            itemBuilder: (_) => [
                  const PopupMenuItem(value: 0, child: Text('教务 / 文件导入')),
                  const PopupMenuItem(value: 1, child: Text('作息时间表')),
                  PopupMenuItem(
                      value: 2,
                      enabled: !store.isEmpty,
                      child: const Text('清除课表'))
                ])
      ];
  Widget _header(BuildContext context, {required bool embedded}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
      child: Row(
        children: [
          // 修复（审查反馈 8）：页面标题字号原来各页各写一个数字（20/21/24/18），
          // 统一换成主题里的 pageTitleStyle。
          Expanded(child: _tabBar(context)),
          if (embedded) ...[
            ..._actions(context),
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

  // T45 修复：整个同步状态条（含"已同步到 XXX"/"已按对端的清空操作清空课表"这些小字）
  // 按用户原话"课表同步去掉就行，这个不用提醒"整个删掉，调用处也已经去掉。

  // T46 修复："今明"视图连同它专用的 _todayBody()/_daySection() 一起删掉——
  // 现在只有周视图一种展示，_weekBody() 下面直接改成网格。

  List<Widget> _weekBody() {
    final all = store.thisWeek;
    if (all.isEmpty) {
      return [
        SliverToBoxAdapter(
          // 修复（审查反馈 11）：原来只有一行字说"点右上角"，却没给出按钮，统一换成
          // EmptyState 组件，直接给一个能点的「教务导入」按钮。
          child: Padding(
            padding: const EdgeInsets.fromLTRB(0, 24, 0, 0),
            child: EmptyState(
              icon: Icons.calendar_month_outlined,
              title: '还没有课表',
              message: '登录学校教务抓取，或导入 CSV / XLSX / ICS 文件',
              actionLabel: '教务导入',
              onAction: _showEduImportGuide,
            ),
          ),
        ),
      ];
    }
    // 未提供校历时先展示全部课程，避免误认本周为第一周。
    final sem = store.semester;
    final autoWeek = sem != null
        ? defaultDisplayWeek(DateTime.now(), sem.startMonday, sem.totalWeeks)
        : null;
    final week = (_selectedWeek ?? autoWeek)?.clamp(1, sem?.totalWeeks ?? 60);
    final filtered =
        week == null ? all : all.where((c) => c.inWeek(week)).toList();
    return [
      if (store.practices.isNotEmpty)
        SliverToBoxAdapter(
            child: ExpansionTile(title: const Text('实践课程'), children: [
          for (final text in store.practices) ListTile(title: Text(text))
        ])),
      if (sem != null || all.any((c) => c.credits > 0 || c.weeks.isNotEmpty))
        SliverToBoxAdapter(
            child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                    icon: const Icon(Icons.info_outline_rounded, size: 16),
                    label: Text(sem == null ? '学期概览' : '${sem.name} · 学期概览',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    onPressed: () => showModalBottomSheet<void>(
                        context: context,
                        builder: (ctx) => SafeArea(
                            child: SingleChildScrollView(
                                child: _semesterOverview(ctx, week))))))),
      if (sem == null && all.any((c) => c.weeks.isNotEmpty))
        SliverToBoxAdapter(
            child: TextButton.icon(
                icon: const Icon(Icons.calendar_today_outlined),
                label: const Text('设置开学周一，按校历筛选课程'),
                onPressed: () => _editSemesterStartMonday(
                    context,
                    SemesterMeta(
                        name: '当前学期',
                        startMonday: DateTime.now().subtract(
                            Duration(days: DateTime.now().weekday - 1)),
                        totalWeeks: 20)))),
      if (week != null)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
            child: Row(
              children: [
                IconButton(
                  tooltip: '上一周',
                  onPressed: week > 1
                      ? () => setState(() => _selectedWeek = week - 1)
                      : null,
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
                Builder(builder: (context) {
                  final now = DateTime.now();
                  final previewNext = _selectedWeek == null &&
                      now.weekday == DateTime.sunday &&
                      now.hour >= 20;
                  return Flexible(
                      child: TextButton(
                          onPressed: () =>
                              _chooseWeek(week, sem?.totalWeeks ?? 60),
                          child: Text(
                              previewNext ? '第 $week 周 · 已提前预览下周' : '第 $week 周',
                              style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: context.ink))));
                }),
                IconButton(
                  tooltip: '下一周',
                  onPressed: week < (sem?.totalWeeks ?? 60)
                      ? () => setState(() => _selectedWeek = week + 1)
                      : null,
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
                if (autoWeek != null && week != autoWeek)
                  TextButton(
                    onPressed: () => setState(() => _selectedWeek = null),
                    child: const Text('回到本周'),
                  ),
              ],
            ),
          ),
        ),
      if (week != null && filtered.isEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
            child: Text('第 $week 周没有课',
                style: TextStyle(fontSize: 14, color: context.subtle)),
          ),
        ),
      // T46 修复：按参考图样式改成网格周视图——左侧节次/时间轴、顶部周一到周日、
      // 课程按真实时间跨节次显示成色块，不再是按天分组的纵向列表。
      SliverLayoutBuilder(
          builder: (context, constraints) => SliverToBoxAdapter(
              child: SizedBox(
                  height: (constraints.viewportMainAxisExtent -
                          constraints.precedingScrollExtent)
                      .clamp(610.0, double.infinity),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
                    child: _WeekGrid(
                      periods: store.periods,
                      courses: filtered,
                      startMonday: sem?.startMonday,
                      week: week,
                    ),
                  )))),
    ];
  }

  Widget _semesterOverview(BuildContext context, int? week) {
    final sem = store.semester;
    final courses = store.thisWeek;
    if (sem == null &&
        courses.every((c) => c.credits == 0 && c.weeks.isEmpty)) {
      return const SizedBox.shrink();
    }
    final uniqueNames = courses.map((c) => c.name).toSet().length;
    // 同一门课按名称去重计学分：取第一门有学分的记录。
    final byName = <String, double>{};
    for (final c in courses) {
      if (c.credits > 0 && !byName.containsKey(c.name)) {
        byName[c.name] = c.credits;
      }
    }
    final credits = byName.values.fold<double>(0, (a, b) => a + b);
    final minutes = courses.fold<int>(0, (sum, c) => sum + (c.end - c.start));
    final stats = <String, String>{
      '课程': '$uniqueNames 门',
      '总学分': credits > 0
          ? credits.toStringAsFixed(credits == credits.roundToDouble() ? 0 : 1)
          : '—',
      '总课时': '${(minutes / 45).toStringAsFixed(1)} 节',
      '本周进度':
          sem != null && week != null ? '第 $week / ${sem.totalWeeks} 周' : '—',
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: context.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: context.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(sem == null ? '学期概览' : '${sem.name} · 学期概览',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: context.ink)),
                ),
                if (sem != null)
                  // P1-2 修复：起始周一是自动猜的（9 月/3 月第一个周一），不一定对得上真实校历，
                  // 这里给一个手动确认/修正入口，别让用户卡在猜错的周视图里。
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _editSemesterStartMonday(context, sem),
                    // 修复：原来 6/3 的内边距点击区域只有约 20dp 高，太容易点不中；
                    // 用 ConstrainedBox 保证至少 44dp 高的点击区域，视觉上文字大小不变。
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '第1周周一 ${sem.startMonday.month}月${sem.startMonday.day}日',
                              style: TextStyle(
                                  fontSize: 11.5, color: context.subtle),
                            ),
                            const SizedBox(width: 2),
                            Icon(Icons.edit_outlined,
                                size: 13, color: context.subtle),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 18,
              runSpacing: 6,
              children: [
                for (final entry in stats.entries)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(entry.value,
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: context.ink)),
                      Text(entry.key,
                          style:
                              TextStyle(fontSize: 11.5, color: context.subtle)),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 弹出日期选择器，确认/修正学期第一周周一，不影响已识别的学期名称与总周数。
  Future<void> _editSemesterStartMonday(
      BuildContext context, SemesterMeta sem) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: sem.startMonday,
      firstDate: DateTime(sem.startMonday.year - 1),
      lastDate: DateTime(sem.startMonday.year + 1),
      selectableDayPredicate: (d) => d.weekday == DateTime.monday,
      helpText: '选第 1 周的周一（对照校历）',
    );
    if (picked == null) return;
    await store.setSemesterStartMonday(picked);
    if (!mounted || !context.mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('已把第 1 周周一改为 ${picked.month}月${picked.day}日'),
    ));
  }

  List<Widget> _examsBody() {
    final exams = store.exams;
    if (exams.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
            child: Text('还没有考试安排，导入教务 JSON 后在这里查看',
                style: TextStyle(fontSize: 14, color: context.subtle)),
          ),
        ),
      ];
    }
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
          child: Column(
            children: [
              for (final exam in exams)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: context.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: context.line),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(exam.course,
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: context.ink)),
                      const SizedBox(height: 4),
                      Text(
                          '${exam.dateLabel} ${exam.timeLabel}'
                          '${exam.room.isEmpty ? '' : ' · ${exam.room}'}'
                          '${exam.seat.isEmpty ? '' : ' · 座位 ${exam.seat}'}',
                          style:
                              TextStyle(fontSize: 13, color: context.subtle)),
                      if (exam.note.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(exam.note,
                              style: TextStyle(
                                  fontSize: 12, color: context.subtle)),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    ];
  }

  List<Widget> _gradesBody() {
    final grades = store.grades;
    if (grades.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
            child: Text('还没有成绩记录，导入教务 JSON 后在这里查看',
                style: TextStyle(fontSize: 14, color: context.subtle)),
          ),
        ),
      ];
    }
    var creditSum = 0.0;
    var gpaWeighted = 0.0;
    for (final g in grades) {
      creditSum += g.credits;
      gpaWeighted += g.gpa * g.credits;
    }
    final avgGpa = creditSum > 0 ? gpaWeighted / creditSum : 0.0;
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
          child: Text(
              '共 ${grades.length} 门 · 总学分 ${creditSum.toStringAsFixed(1)} · 加权绩点 ${avgGpa.toStringAsFixed(2)}',
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: context.ink)),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
          child: Column(
            children: [
              for (final g in grades)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: context.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: context.line),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(g.course,
                                style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: context.ink)),
                            if (g.term.isNotEmpty || g.category.isNotEmpty)
                              Text(
                                  [g.term, g.category]
                                      .where((s) => s.isNotEmpty)
                                      .join(' · '),
                                  style: TextStyle(
                                      fontSize: 12, color: context.subtle)),
                          ],
                        ),
                      ),
                      Text(
                          '${g.score > 0 ? g.score.toStringAsFixed(g.score == g.score.roundToDouble() ? 0 : 1) : '—'} 分 · 绩点 ${g.gpa.toStringAsFixed(1)}',
                          style:
                              TextStyle(fontSize: 12.5, color: context.subtle)),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    ];
  }
}

// T46 新增：网格周视图。左侧节次/时间轴 + 顶部周一到周日，课程按真实上课时间
// 纵向定位、按时长拉伸高度，同一时间多门课左右并排不重叠。取代原来按天分组的纵向列表。
class _WeekGrid extends StatelessWidget {
  const _WeekGrid(
      {required this.periods,
      required this.courses,
      this.startMonday,
      this.week});
  final List<(int, int)> periods;

  final List<ScheduleCourse> courses;
  final DateTime? startMonday;
  final int? week;

  static const _axisWidth = 46.0;
  static const _headerHeight = 44.0;
  @override
  Widget build(BuildContext context) {
    if (courses.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Center(
          child: Text('本周没有课', style: TextStyle(color: context.subtle)),
        ),
      );
    }
    final today = DateTime.now();
    final sm = startMonday;
    final monday = sm == null
        ? DateTime(today.year, today.month, today.day - today.weekday + 1)
        : DateTime(sm.year, sm.month, sm.day);
    final weekMonday =
        monday.add(Duration(days: sm == null ? 0 : ((week ?? 1) - 1) * 7));
    bool isToday(int weekday) {
      final wm = weekMonday;
      final d = wm.add(Duration(days: weekday - 1));
      return d.year == today.year &&
          d.month == today.month &&
          d.day == today.day;
    }

    var minStart = 8 * 60;
    var maxEnd = 20 * 60;
    for (final c in courses) {
      if (periods.first.$1 < minStart) minStart = periods.first.$1;
      if (periods.last.$2 > maxEnd) maxEnd = periods.last.$2;
      if (c.start < minStart) minStart = c.start;
      if (c.end > maxEnd) maxEnd = c.end;
    }
    minStart = (minStart ~/ 60) * 60;
    maxEnd = ((maxEnd + 59) ~/ 60) * 60;

    final byDay = <int, List<ScheduleCourse>>{};
    for (final c in courses) {
      byDay.putIfAbsent(c.weekday, () => []).add(c);
    }
    // 修复（审查反馈）：颜色原来按课程名字符编码求和分配，相邻课程容易撞成同一个颜色；
    // 改成按课程第一次出现的顺序依次分配，撞色概率小很多。
    final colorIndexOf = <String, int>{};
    for (final c in courses) {
      colorIndexOf.putIfAbsent(c.name, () => colorIndexOf.length);
    }
    // Overlapping courses share a day column instead of painting over each other.
    final lanes = <ScheduleCourse, ({int lane, int count})>{};
    for (final day in byDay.values) {
      day.sort((a, b) => a.start.compareTo(b.start));
      var first = 0;
      while (first < day.length) {
        var end = day[first].end;
        var last = first + 1;
        while (last < day.length && day[last].start < end) {
          if (day[last].end > end) end = day[last].end;
          last++;
        }
        for (var i = first; i < last; i++) {
          lanes[day[i]] = (lane: i - first, count: last - first);
        }
        first = last;
      }
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth - _axisWidth;
        final fitWidth = available / 7;
        final dayColumnWidth = fitWidth.clamp(1.0, double.infinity);
        final gridHeight =
            (constraints.maxHeight - _headerHeight - 20).clamp(1.0, 2000.0);
        final pxPerMinute = gridHeight / (maxEnd - minStart);
        final wm = weekMonday;
        final grid = SizedBox(
          width: _axisWidth + dayColumnWidth * 7,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: _headerHeight,
                child: Row(
                  children: [
                    const SizedBox(width: _axisWidth),
                    for (var d = 1; d <= 7; d++)
                      Container(
                        width: dayColumnWidth,
                        decoration: isToday(d)
                            ? BoxDecoration(
                                color: context.accent.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(8),
                              )
                            : null,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(weekdayNames[d - 1],
                                  style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: isToday(d)
                                          ? context.accent
                                          : context.ink)),
                              Text(
                                '${wm.add(Duration(days: d - 1)).month}/'
                                '${wm.add(Duration(days: d - 1)).day}',
                                style: TextStyle(
                                    fontSize: 10,
                                    color: isToday(d)
                                        ? context.accent
                                        : context.subtle),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              SizedBox(
                height: gridHeight + 19,
                child: Stack(
                  children: [
                    for (final (i, time) in periods.indexed)
                      Positioned(
                          top: (time.$1 - minStart) * pxPerMinute + 8,
                          left: 0,
                          right: 0,
                          height: (time.$2 - time.$1) * pxPerMinute,
                          child: Row(children: [
                            SizedBox(
                                width: _axisWidth,
                                child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                        '${i + 1}\n${formatMinutes(time.$1)}\n${formatMinutes(time.$2)}',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                            fontSize: 11,
                                            height: 1.06,
                                            color: context.subtle)))),
                            Expanded(
                                child: Align(
                                    alignment: Alignment.topCenter,
                                    child: Divider(
                                        height: 1, color: context.line)))
                          ])),
                    for (var d = 0; d <= 7; d++)
                      Positioned(
                        left: _axisWidth + d * dayColumnWidth,
                        top: 0,
                        bottom: 0,
                        child: Container(width: 1, color: context.line),
                      ),
                    for (var d = 1; d <= 7; d++)
                      for (final c in byDay[d] ?? const <ScheduleCourse>[])
                        Positioned(
                          left: _axisWidth +
                              (d - 1 + lanes[c]!.lane / lanes[c]!.count) *
                                  dayColumnWidth +
                              1,
                          width: (dayColumnWidth / lanes[c]!.count - 2)
                              .clamp(1.0, dayColumnWidth),
                          top: (c.start - minStart) * pxPerMinute + 9,
                          height: ((c.end - c.start) * pxPerMinute - 2)
                              .clamp(2.0, gridHeight + 2),
                          child: _CourseBlock(
                              course: c, colorIndex: colorIndexOf[c.name]!),
                        ),
                  ],
                ),
              ),
            ],
          ),
        );
        return MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.12, child: grid);
      },
    );
  }
}

/// 网格里的单门课色块：颜色按课程第一次出现的顺序分配（colorIndex 由 _WeekGrid 统一算好传
/// 进来），同一门课固定一个颜色，相邻课程不容易撞色。
/// 修复（审查反馈）：原来只有 Tooltip，手机上点了没反应；现在点一下弹底部面板看时间和
/// 教室，色块本身只显示课程名，在变窄的列里不容易溢出。
class _CourseBlock extends StatelessWidget {
  const _CourseBlock({required this.course, required this.colorIndex});

  final ScheduleCourse course;
  final int colorIndex;

  static const _palette = [
    Color(0xFF5B8DEF),
    Color(0xFF2BB673),
    Color(0xFFF7A23B),
    Color(0xFFE2555A),
    Color(0xFF9D6BE0),
    Color(0xFF2AB7CA),
    Color(0xFFE07B9B),
    Color(0xFF6E7F8D),
  ];

  void _showDetail(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(course.name,
                  style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: ctx.ink)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Icon(Icons.schedule_rounded, size: 16, color: ctx.subtle),
                  const SizedBox(width: 6),
                  Text(
                      '${course.weekdayLabel} ${formatMinutes(course.start)}'
                      '-${formatMinutes(course.end)}',
                      style: TextStyle(fontSize: 13.5, color: ctx.ink)),
                ],
              ),
              if (course.room.isNotEmpty) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(Icons.room_outlined, size: 16, color: ctx.subtle),
                    const SizedBox(width: 6),
                    Text(course.room,
                        style: TextStyle(fontSize: 13.5, color: ctx.ink)),
                  ],
                ),
              ],
              if (course.teacher.isNotEmpty) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(Icons.person_outline_rounded,
                        size: 16, color: ctx.subtle),
                    const SizedBox(width: 6),
                    Text(course.teacher,
                        style: TextStyle(fontSize: 13.5, color: ctx.ink)),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final color = _palette[colorIndex % _palette.length];
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _showDetail(context),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(6),
          border: Border(left: BorderSide(color: color, width: 3)),
        ),
        child: LayoutBuilder(
            builder: (context, box) => Text(course.name,
                maxLines: (box.maxHeight / 14).floor().clamp(1, 6),
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 12,
                    height: 1.1,
                    fontWeight: FontWeight.w600,
                    color: context.ink))),
      ),
    );
  }
}
