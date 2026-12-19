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

enum _ScheduleTab { courses, exams, grades }

class _SchedulePageState extends State<SchedulePage> {
  _ScheduleView _view = _ScheduleView.week;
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
              const Text('方式 A（推荐）：点「打开内置教务窗口」在 App 内登录 jwglxt.haut.edu.cn，进入课表/考试/成绩页面后点抓取，自动识别并导入。'),
              const SizedBox(height: 6),
              const Text('方式 B：在电脑浏览器登录 http://jwglxt.haut.edu.cn 并进入课表页面，按 F12 打开控制台粘贴只读探针脚本；它只复制字段名与脱敏结构，不含姓名、学号、密码或 Cookie。'),
              const SizedBox(height: 6),
              const Text('方式 C：直接导入 JSON（courses / semester / exams / grades）或 CSV / XLSX 课表文件。'),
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
          _ScheduleTab.courses =>
            _view == _ScheduleView.today ? _todayBody() : _weekBody(),
          _ScheduleTab.exams => _examsBody(),
          _ScheduleTab.grades => _gradesBody(),
        };
        final content = CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: _tabBar(context)),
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

  Widget _tabBar(BuildContext context) {
    Widget tab(String label, _ScheduleTab value) {
      final selected = _tab == value;
      return Pressable(
        scale: 0.95,
        onTap: () => setState(() => _tab = value),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? context.chip : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border:
                Border.all(color: selected ? Colors.transparent : context.line),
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
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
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
    final all = store.thisWeek;
    if (all.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
            child: Text('还没有课表：点右上角「教务导入」登录学校教务抓取，或导入 CSV / XLSX / ICS 文件',
                style: TextStyle(fontSize: 14, color: context.subtle, height: 1.5)),
          ),
        ),
      ];
    }
    // 没有学期信息时也按「第几周」过滤：以本周为第 1 周起算，课程只要有周次就能分开。
    final sem = store.semester;
    final autoWeek = sem != null
        ? defaultDisplayWeek(DateTime.now(), sem.startMonday, sem.totalWeeks)
        : _inferWeekFromCourses();
    final week = (_selectedWeek ?? autoWeek)
        ?.clamp(1, sem?.totalWeeks ?? 60);
    final filtered = week == null
        ? all
        : all.where((c) => c.inWeek(week)).toList();
    final byDay = <int, List<ScheduleCourse>>{};
    for (final course in filtered) {
      byDay.putIfAbsent(course.weekday, () => []).add(course);
    }
    return [
      SliverToBoxAdapter(child: _semesterOverview(context, week)),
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
                  return Text(
                      previewNext ? '第 $week 周 · 已提前预览下周' : '第 $week 周',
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
      for (var weekday = 1; weekday <= 7; weekday++)
        if (byDay[weekday] case final courses?)
          _daySection(context, weekdayNames[weekday - 1], courses, empty: ''),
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
    if (sem == null && courses.every((c) => c.credits == 0 && c.weeks.isEmpty)) {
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
      '总学分': credits > 0 ? credits.toStringAsFixed(credits == credits.roundToDouble() ? 0 : 1) : '—',
      '总课时': '${(minutes / 45).toStringAsFixed(1)} 节',
      '本周进度': sem != null && week != null ? '第 $week / ${sem.totalWeeks} 周' : '—',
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
            Text(sem == null ? '学期概览' : '${sem.name} · 学期概览',
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: context.ink)),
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
                      Text('${exam.dateLabel} ${exam.timeLabel}'
                          '${exam.room.isEmpty ? '' : ' · ${exam.room}'}'
                          '${exam.seat.isEmpty ? '' : ' · 座位 ${exam.seat}'}',
                          style: TextStyle(fontSize: 13, color: context.subtle)),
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
                          style: TextStyle(fontSize: 12.5, color: context.subtle)),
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