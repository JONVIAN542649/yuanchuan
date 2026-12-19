import 'dart:async';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/schedule_models.dart';
import '../services/edu_import.dart';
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

  Future<void> _showEduImportGuide() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('教务导入（河工大 · 正方 V-9.0）'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                  '方式 A（推荐）：点「打开内置教务窗口」在 App 内登录 jwglxt.haut.edu.cn，进入课表/考试/成绩页面后点抓取，自动识别并导入。'),
              const SizedBox(height: 6),
              const Text(
                  '方式 B：在电脑浏览器登录 http://jwglxt.haut.edu.cn 并进入课表页面，按 F12 打开控制台粘贴只读探针脚本；它只复制字段名与脱敏结构，不含姓名、学号、密码或 Cookie。'),
              const SizedBox(height: 6),
              const Text(
                  '方式 C：直接导入 JSON（courses / semester / exams / grades）或 CSV / XLSX 课表文件。'),
              const SizedBox(height: 6),
              const Text('导入后，课表 / 考试 / 成绩与学期进度都会自动同步到已配对设备。'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(
                  const ClipboardData(text: hautZhengfangProbeScript));
              if (ctx.mounted) Navigator.pop(ctx);
              _toast('探针脚本已复制');
            },
            child: const Text('复制探针脚本'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => EduWebViewImportPage(appState: app),
                ),
              );
            },
            child: const Text('打开内置教务窗口'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              unawaited(_import());
            },
            child: const Text('选择 JSON 文件导入'),
          ),
        ],
      ),
    );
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
            if (!widget.embedded) SliverToBoxAdapter(child: _tabBar(context)),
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
            title: const Text('课表'),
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
        IconButton(
          tooltip: '教务导入',
          onPressed: _showEduImportGuide,
          icon: const Icon(Icons.school_outlined),
        ),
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
          // 修复（审查反馈 8）：页面标题字号原来各页各写一个数字（20/21/24/18），
          // 统一换成主题里的 pageTitleStyle。
          Expanded(child: _tabBar(context)),
          if (embedded) ...[
            const SizedBox(width: 4),
            IconButton(
              tooltip: '教务导入',
              onPressed: _showEduImportGuide,
              icon: const Icon(Icons.school_outlined),
            ),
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
    // 没有学期信息时也按「第几周」过滤：以本周为第 1 周起算，课程只要有周次就能分开。
    final sem = store.semester;
    final autoWeek = sem != null
        ? defaultDisplayWeek(DateTime.now(), sem.startMonday, sem.totalWeeks)
        : _inferWeekFromCourses();
    final week = (_selectedWeek ?? autoWeek)?.clamp(1, sem?.totalWeeks ?? 60);
    final filtered =
        week == null ? all : all.where((c) => c.inWeek(week)).toList();
    return [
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
                  return Text(previewNext ? '第 $week 周 · 已提前预览下周' : '第 $week 周',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: context.ink));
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
                      .clamp(160.0, double.infinity),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
                    child: _WeekGrid(
                      courses: filtered,
                      startMonday: sem?.startMonday,
                      week: week,
                    ),
                  )))),
    ];
  }

  /// 没有学期元数据时，取所有课程里最大的周次当作总周数，并把当前周当第 1 周。
  int? _inferWeekFromCourses() {
    final all = store.thisWeek;
    if (all.every((c) => c.weeks.isEmpty)) return null;
    return 1;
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
  const _WeekGrid({required this.courses, this.startMonday, this.week});

  final List<ScheduleCourse> courses;
  final DateTime? startMonday;
  final int? week;

  static const _axisWidth = 40.0;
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
    final weekMonday = monday.add(Duration(days: ((week ?? 1) - 1) * 7));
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
                    for (var h = minStart; h <= maxEnd; h += 60)
                      Positioned(
                        top: (h - minStart) * pxPerMinute + 8,
                        left: 0,
                        right: 0,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: _axisWidth,
                              child: Transform.translate(
                                offset: const Offset(0, -6),
                                child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text('${h ~/ 60}:00',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                            fontSize: 11,
                                            color: context.subtle))),
                              ),
                            ),
                            Expanded(
                                child: Divider(height: 1, color: context.line)),
                          ],
                        ),
                      ),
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
