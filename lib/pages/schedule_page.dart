import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/schedule_models.dart';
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
    this.now,
    super.key,
  });

  final AppState appState;

  /// 电脑端内嵌在插件面板里时为 true：不画自己的 AppBar。
  final bool embedded;
  final VoidCallback? onClose;
  final DateTime Function()? now;

  @override
  State<SchedulePage> createState() => _SchedulePageState();
}

class _SchedulePageState extends State<SchedulePage> {
  int? _selectedWeek;
  bool _importing = false;

  AppState get app => widget.appState;
  ScheduleStore get store => app.scheduleStore;
  DateTime _now() => widget.now?.call() ?? DateTime.now();
  SemesterMeta? get _effectiveSemester {
    final saved = store.semester;
    if (saved != null) return saved;
    if (!store.courses.any((c) => c.weeks.isNotEmpty)) return null;
    final inferred = inferFallbackSemester(_now(), store.courses);
    final cachedStart = store.inferredSemesterStartMonday;
    if (cachedStart != null) {
      final now = _now();
      final today = DateTime(now.year, now.month, now.day);
      // 缓存锚点只在同一个学期的合理区间内复用，跨到下一学期时重新按日期推算，
      // 避免过期锚点把「本周」钳到第 1 周或最后一周末尾。
      final minDay = cachedStart.subtract(const Duration(days: 14));
      final maxDay = cachedStart
          .add(Duration(days: (inferred.totalWeeks + 4) * 7));
      if (!today.isBefore(minDay) && !today.isAfter(maxDay)) {
        return SemesterMeta(
          name: inferred.name,
          startMonday: cachedStart,
          totalWeeks: inferred.totalWeeks,
        );
      }
    }
    return inferred;
  }

  /// 按日期公式算出的「本周」周次（不含周日 20:00 提前预览偏移）。
  int? get _currentWeek {
    final sem = _effectiveSemester;
    if (sem == null) return null;
    return currentTeachingWeek(_now(), sem.startMonday, sem.totalWeeks);
  }

  void _backToCurrentWeek() {
    final sem = _effectiveSemester;
    if (sem == null) return;
    final now = _now();
    final current = currentTeachingWeek(now, sem.startMonday, sem.totalWeeks);
    final defaultWeek =
        defaultDisplayWeek(now, sem.startMonday, sem.totalWeeks);
    setState(() {
      // 非预览时段置回 null，让后续跨周自动跟随「本周」；周日 20:00 预览时段
      // 显式锁定到按日期算出的「本周」，确保点一次就离开下周预览。
      _selectedWeek = current == defaultWeek ? null : current;
    });
  }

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
                          child: const Text('选择本地文件（JSON / CSV / XLSX / PDF）')),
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
                    title: Text(_weekLabel(i)),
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
        final body = _weekBody();
        final content = CustomScrollView(
          slivers: [
            if (_events.isNotEmpty)
              SliverToBoxAdapter(
                  child: ExpansionTile(
                      title: const Text('本周系统日历 · 仅本机'),
                      children: [
                    for (final e in _events) ListTile(title: Text(e))
                  ])),
            // T45 修复：用户原话"课表同步去掉就行，这个不用提醒"——去掉这行状态条。
            ...body,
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

  int? get _week {
    final sem = _effectiveSemester;
    final total = sem == null ? 60 : (sem.totalWeeks < 1 ? 1 : sem.totalWeeks);
    final defaultWeek = sem != null
        ? defaultDisplayWeek(_now(), sem.startMonday, total)
        : null;
    return (_selectedWeek ?? defaultWeek)?.clamp(1, total);
  }

  String _weekLabel(int week) {
    final sem = _effectiveSemester;
    final start = sem?.startMonday;
    if (sem == null || start == null) return '第 $week 周';
    final mon = start.add(Duration(days: (week - 1) * 7));
    final sun = mon.add(const Duration(days: 6));
    final range = '${mon.month}/${mon.day}–${sun.month}/${sun.day}';
    if (week == currentTeachingWeek(_now(), start, sem.totalWeeks)) {
      return '第 $week 周（本周）· $range';
    }
    return '第 $week 周 · $range';
  }

  Widget _tabBar(BuildContext context) {
    final week = _week;
    final sem = _effectiveSemester;
    final count = sem?.totalWeeks ?? 60;
    return LayoutBuilder(builder: (ctx, box) {
      final wide = box.maxWidth > 460;
      Widget step(bool next) {
        final label = next ? '下一周' : '上一周';
        final enabled = week != null && (next ? week < count : week > 1);
        final move = enabled
            ? () => setState(() => _selectedWeek = week + (next ? 1 : -1))
            : null;
        final icon = Icon(next ? Icons.chevron_right : Icons.chevron_left);
        if (!wide) {
          return IconButton(
              onPressed: move,
              tooltip: label,
              icon: icon,
              style: IconButton.styleFrom(
                  minimumSize: const Size(32, 44), padding: EdgeInsets.zero));
        }
        return TextButton.icon(
            onPressed: move,
            icon: icon,
            label: Text(label),
            iconAlignment: next ? IconAlignment.end : IconAlignment.start);
      }

      return Row(children: [
        const Text('课表',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 19)),
        const SizedBox(width: 4),
        if (week != null) ...[
          Expanded(
              child: Center(
                  child: Container(
                      decoration: BoxDecoration(
                          color: context.chip,
                          borderRadius: BorderRadius.circular(32)),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        step(false),
                        Flexible(
                            child: TextButton(
                                style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 2)),
                                onPressed: () => _chooseWeek(week, count),
                                child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                              sem != null &&
                                                      week == _currentWeek
                                                  ? '第 $week 周 · 本周'
                                                  : '第 $week 周',
                                              style: TextStyle(
                                                  color: context.ink,
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: wide ? 15 : 13)),
                                          const Icon(Icons.expand_more,
                                              size: 16)
                                        ])))),
                        step(true),
                      ])))),
        ] else if (store.courses.isNotEmpty)
          TextButton(
              onPressed: () => _editSemesterStartMonday(
                  context,
                  SemesterMeta(
                      name: '当前学期',
                      startMonday: DateTime.now()
                          .subtract(Duration(days: DateTime.now().weekday - 1)),
                      totalWeeks: 20)),
              child: const Row(mainAxisSize: MainAxisSize.min, children: [
                Text('本周'),
                Icon(Icons.arrow_drop_down_rounded, size: 18)
              ])),
      ]);
    });
  }

  List<Widget> _actions(BuildContext context) {
    final sem = store.semester;
    final week = _week;
    final currentWeek = _currentWeek;
    final hasOverview = sem != null ||
        store.thisWeek.any((c) => c.credits > 0 || c.weeks.isNotEmpty);
    return [
      if (week != null && currentWeek != null && week != currentWeek)
        Tooltip(
          message: '回到本周',
          child: TextButton(
            onPressed: _backToCurrentWeek,
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 40),
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            child: const Text('回到本周'),
          ),
        ),
      PopupMenuButton<int>(
        tooltip: '更多',
        enabled: !_importing,
        onSelected: (v) {
          if (v == 3) {
            if (hasOverview) {
              showModalBottomSheet<void>(
                context: context,
                builder: (ctx) => SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _semesterOverview(ctx, _week),
                        if (sem == null)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                            child: OutlinedButton.icon(
                              icon: const Icon(Icons.calendar_today_outlined,
                                  size: 16),
                              label: const Text('设置开学周一，按校历筛选课程'),
                              onPressed: () {
                                Navigator.pop(ctx);
                                _editSemesterStartMonday(
                                  context,
                                  SemesterMeta(
                                    name: '当前学期',
                                    startMonday: DateTime.now().subtract(
                                      Duration(
                                          days: DateTime.now().weekday - 1),
                                    ),
                                    totalWeeks: 20,
                                  ),
                                );
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            } else {
              _editSemesterStartMonday(
                context,
                SemesterMeta(
                  name: '当前学期',
                  startMonday: DateTime.now().subtract(
                    Duration(days: DateTime.now().weekday - 1),
                  ),
                  totalWeeks: 20,
                ),
              );
            }
          } else if (v == 0) {
            _showEduImportGuide();
          } else if (v == 1) {
            _editPeriods();
          } else {
            _confirmClear();
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(
            value: 3,
            enabled: !store.isEmpty,
            child: Text(
              sem == null ? '设置开学日期 · 学期概览' : '${sem.name} · 学期概览',
            ),
          ),
          const PopupMenuItem(value: 0, child: Text('教务 / 文件导入')),
          const PopupMenuItem(value: 1, child: Text('作息时间表')),
          PopupMenuItem(
            value: 2,
            enabled: !store.isEmpty,
            child: const Text('清除课表'),
          ),
        ],
      ),
    ];
  }
  Widget _header(BuildContext context, {required bool embedded}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 4, 8),
      child: Row(
        children: [
          Expanded(child: _tabBar(context)),
          if (embedded) ..._actions(context),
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
    if (all.isEmpty && store.practices.isEmpty) {
      return [
        SliverToBoxAdapter(
          // 修复（审查反馈 11）：原来只有一行字说"点右上角"，却没给出按钮，统一换成
          // EmptyState 组件，直接给一个能点的「教务导入」按钮。
          child: Padding(
            padding: const EdgeInsets.fromLTRB(0, 24, 0, 0),
            child: EmptyState(
              icon: Icons.calendar_month_outlined,
              title: '还没有课表',
              message: '登录学校教务抓取，或导入 CSV / XLSX / PDF / JSON 文件',
              actionLabel: '教务导入',
              onAction: _showEduImportGuide,
            ),
          ),
        ),
      ];
    }

    final sem = _effectiveSemester;
    final week = _week;
    final practice = practicesForWeek(store.practices, week);
    final filtered = coursesForWeek(all, week ?? 1, store.periods);
    final now = _now();
    final currentWeek = _currentWeek;
    return [
      if (sem != null &&
          currentWeek != null &&
          now.weekday == DateTime.sunday &&
          now.hour >= 20 &&
          week != currentWeek)
        const SliverToBoxAdapter(child: Center(child: Text('已提前预览下周'))),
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
      // 模块六修复：去掉伪玻璃模糊底色，改为纯平表面；网格永远按固定节次等高布局，
      // 不随课程起止时间（如午间 12:50-14:20 非标课时）缩放整周。
      SliverLayoutBuilder(
          builder: (context, constraints) => SliverToBoxAdapter(
              child: SizedBox(
                  height: (constraints.viewportMainAxisExtent -
                          constraints.precedingScrollExtent -
                          (practice.isEmpty ? 0 : 58))
                      .clamp(610.0, double.infinity),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
                    child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: ColoredBox(
                            color: context.surface,
                            child: _WeekGrid(
                              periods: store.periods,
                              courses: filtered,
                              allCourses: all,
                              startMonday: sem?.startMonday,
                              week: week,
                            ))),
                  )))),
      if (practice.isNotEmpty)
        SliverToBoxAdapter(
            child: ExpansionTile(
                key: ValueKey(week),
                title: Text('实践课程（本周 ${practice.length} 门 · 默认收起）'),
                children: [
              for (final text in practice) ListTile(title: Text(text))
            ])),
    ];
  }

  Widget _semesterOverview(BuildContext context, int? week) {
    final sem = _effectiveSemester;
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
}

// T46 新增：网格周视图。左侧节次/时间轴 + 顶部周一到周日，课程按真实上课时间
// 纵向定位、按时长拉伸高度。
//
// 模块六修复：
// - 网格永远按 periods 数量等高分配每节行高（与课程起止时间无关），午休/晚休只
//   保留 schedule-gap-4 / schedule-gap-8 两段纯空白分隔带；非标准课时（如
//   12:50-14:20 午间实训）通过分段坐标映射落在对应分隔带内，绝不压缩整周网格；
// - 同日相互重叠的课程聚合为撞课组：网格内只占完整单列宽渲染当前置顶课程，
//   右上角显示 `+N` 冲突徽标，点卡片或徽标弹出面板列出全部重叠课程并可切换置顶；
// - 卡片纯平低饱和莫兰迪色块，三要素固定为「顶部课程名 / 紧贴底部教室 / 其上方
//   小一号教师」，当日表头改为黑白灰高亮，不再写死橙色。

/// 固定节次网格的分段坐标映射。
///
/// - [periodTop] / [periodBottom]：第 [i] 节（0 起）的顶部 / 底部纵坐标，严格等高；
/// - [minuteToGridY]：把当天分钟数映射到网格坐标：
///   1. 精确命中某节开始 `periods[i].$1` / 结束 `periods[i].$2`，直接锚定该节
///      顶部 / 底部坐标；
///   2. 落在某节内部，在该节顶部到底部之间线性插值；
///   3. 落在两节之间（普通课间或午休 / 晚休分隔带），在前后相邻边界坐标之间
///      线性插值；午休带边界跨度为 [sectionGap]；
///   4. 早于第 1 节或晚于最后一节，安全夹紧到网格上下边界。
class ScheduleGridGeometry {
  ScheduleGridGeometry({
    required List<(int, int)> periods,
    required this.periodHeight,
    this.sectionGap = 18.0,
  })  : periods = List.unmodifiable(periods),
        _hasNoonGap = periods.length > 4,
        _hasEveningGap = periods.length > 8;

  final List<(int, int)> periods;
  final double periodHeight;
  final double sectionGap;
  final bool _hasNoonGap;
  final bool _hasEveningGap;

  bool get hasNoonGap => _hasNoonGap;
  bool get hasEveningGap => _hasEveningGap;
  int get periodCount => periods.length;

  double get totalGap =>
      ((_hasNoonGap ? 1 : 0) + (_hasEveningGap ? 1 : 0)) * sectionGap;

  double get totalHeight =>
      periods.isEmpty ? 0 : periods.length * periodHeight + totalGap;

  double gapBeforeIndex(int index) =>
      (_hasNoonGap && index >= 4 ? sectionGap : 0) +
      (_hasEveningGap && index >= 8 ? sectionGap : 0);

  /// 第 [index] 节（0 起）顶部纵坐标。
  double periodTop(int index) => index * periodHeight + gapBeforeIndex(index);

  /// 第 [index] 节（0 起）底部纵坐标。
  double periodBottom(int index) => periodTop(index) + periodHeight;

  /// 当天分钟数 → 网格纵坐标（详见类注释）。
  double minuteToGridY(int minute, bool isEnd) {
    if (periods.isEmpty) return 0;
    if (minute < periods.first.$1) return 0;
    if (isEnd) {
      for (var i = 0; i < periods.length; i++) {
        if (minute == periods[i].$2) return periodBottom(i);
      }
    } else {
      for (var i = 0; i < periods.length; i++) {
        if (minute == periods[i].$1) return periodTop(i);
      }
    }
    for (var i = 0; i < periods.length; i++) {
      final (start, end) = periods[i];
      if (minute == start) return periodTop(i);
      if (minute == end) return periodBottom(i);
      if (minute > start && minute < end) {
        final fraction = (minute - start) / (end - start);
        return periodTop(i) + fraction * periodHeight;
      }
      if (i + 1 < periods.length &&
          minute > end &&
          minute < periods[i + 1].$1) {
        final nextStart = periods[i + 1].$1;
        final fraction = (minute - end) / (nextStart - end);
        return periodBottom(i) +
            fraction * (periodTop(i + 1) - periodBottom(i));
      }
    }
    // 晚于最后一节（或落在无法归类的区间）：安全夹紧到网格底部。
    return totalHeight;
  }
}

/// 同一天内相互时间重叠的一组课程。
class _ConflictCluster {
  _ConflictCluster({required this.weekday, required this.courses});

  final int weekday;

  /// 按开始时间、结束时间、id 排好序的全部成员。
  final List<ScheduleCourse> courses;

  int get start => courses.map((c) => c.start).reduce(math.min);
  int get end => courses.map((c) => c.end).reduce(math.max);

  bool get isConflict => courses.length > 1;

  /// 稳定的撞课组标识（星期 + 成员 id），用于徽标 key 与内存置顶状态。
  String get key => '$weekday-${courses.map((c) => c.id).join('+')}';
}

/// 把某天的课程按时间重叠关系聚成冲突组（传递闭包）。
///
/// 结束时间恰好等于下一门开始时间不算重叠（与旧的 lane 分组一致）。
List<_ConflictCluster> _conflictClustersForDay(
    int weekday, List<ScheduleCourse> day) {
  final sorted = List<ScheduleCourse>.of(day)
    ..sort((a, b) {
      final byStart = a.start.compareTo(b.start);
      if (byStart != 0) return byStart;
      final byEnd = a.end.compareTo(b.end);
      if (byEnd != 0) return byEnd;
      return a.id.compareTo(b.id);
    });
  final clusters = <_ConflictCluster>[];
  var index = 0;
  while (index < sorted.length) {
    final members = <ScheduleCourse>[sorted[index]];
    var maxEnd = sorted[index].end;
    var next = index + 1;
    while (next < sorted.length && sorted[next].start < maxEnd) {
      members.add(sorted[next]);
      if (sorted[next].end > maxEnd) maxEnd = sorted[next].end;
      next++;
    }
    clusters.add(_ConflictCluster(weekday: weekday, courses: members));
    index = next;
  }
  return clusters;
}

class _WeekGrid extends StatefulWidget {
  const _WeekGrid({
    required this.periods,
    required this.courses,
    required this.allCourses,
    this.startMonday,
    this.week,
  });

  final List<(int, int)> periods;
  final List<ScheduleCourse> courses, allCourses;
  final DateTime? startMonday;
  final int? week;

  @override
  State<_WeekGrid> createState() => _WeekGridState();
}

class _WeekGridState extends State<_WeekGrid> {
  static const _axisWidth = 46.0;
  static const _headerHeight = 44.0;
  static const _sectionGap = 18.0;
  static const _minPeriodHeight = 56.0;
  static const _cardInset = 4.0;
  static const _minCardHeight = 26.0;
  static const _bottomPadding = 8.0;

  /// 撞课组内用户选择置顶显示的课程 id（内存态，不改写课表数据）。
  final Map<String, String> _pinned = <String, String>{};
  ScrollController? _hScroll;
  int? _hScrollAlignedWeek;

  List<(int, int)> get _periods => widget.periods;
  List<ScheduleCourse> get _courses => widget.courses;
  List<ScheduleCourse> get _allCourses => widget.allCourses;

  @override
  void dispose() {
    _hScroll?.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _WeekGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.week != widget.week) {
      _pinned.clear();
      _hScrollAlignedWeek = null;
    }
  }

  Map<String, int> _buildColorIndexOf(List<ScheduleCourse> all) {
    final map = <String, int>{};
    for (final c in all) {
      map.putIfAbsent(courseLabel(c.name), () => map.length);
    }
    return map;
  }

  ScheduleCourse _primaryFor(_ConflictCluster cluster) {
    if (!cluster.isConflict) return cluster.courses.first;
    final pinnedId = _pinned[cluster.key];
    if (pinnedId != null) {
      for (final c in cluster.courses) {
        if (c.id == pinnedId) return c;
      }
    }
    return cluster.courses.first;
  }

  ({double top, double height}) _cardRect(
      double rawTop, double rawBottom, double gridHeight) {
    var top = rawTop + _cardInset;
    var bottom = rawBottom - _cardInset;
    if (bottom - top < _minCardHeight) {
      final center = (rawTop + rawBottom) / 2;
      top = center - _minCardHeight / 2;
      bottom = center + _minCardHeight / 2;
    }
    if (top < 0) {
      top = 0;
      if (bottom < _minCardHeight) bottom = _minCardHeight;
    }
    if (bottom > gridHeight) {
      bottom = gridHeight;
      if (top > bottom - _minCardHeight) {
        top = math.max(0, bottom - _minCardHeight);
      }
    }
    final height = math.max(_minCardHeight, bottom - top).toDouble();
    final safeHeight =
        math.min(height, math.max(0.0, gridHeight)).toDouble();
    final safeTop =
        top.clamp(0.0, math.max(0.0, gridHeight - safeHeight)).toDouble();
    return (top: safeTop, height: safeHeight);
  }

  Future<void> _showConflictSheet(
      BuildContext context, _ConflictCluster cluster, ScheduleCourse primary) async {
    final total = cluster.courses.length;
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * .72),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  Expanded(
                    child: Text('重叠课程 · $total 门',
                        style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            color: ctx.ink)),
                  ),
                  Text('点选一门置顶',
                      style: TextStyle(fontSize: 12, color: ctx.subtle)),
                ]),
                const SizedBox(height: 4),
                Text(
                  '这些课程在同一时段重叠。点选后显示在本周网格正面，其余收在 +${total - 1} 中。',
                  style: TextStyle(fontSize: 12, color: ctx.subtle, height: 1.4),
                ),
                const SizedBox(height: 10),
                for (final c in cluster.courses)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _conflictOption(ctx, c, c.id == primary.id),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || picked == null) return;
    setState(() => _pinned[cluster.key] = picked);
  }

  Widget _conflictOption(
      BuildContext ctx, ScheduleCourse course, bool selected) {
    final weeks = course.weeks.isEmpty ? '每周' : course.weeks.join('、');
    final infoStyle = TextStyle(fontSize: 12.5, color: ctx.ink, height: 1.35);
    final labelStyle =
        TextStyle(fontSize: 12.5, color: ctx.subtle, height: 1.35);

    Widget infoRow(IconData icon, String label, String value) => Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(icon, size: 13, color: ctx.subtle),
              ),
              const SizedBox(width: 4),
              SizedBox(width: 28, child: Text(label, style: labelStyle)),
              Expanded(child: Text(value, style: infoStyle)),
            ],
          ),
        );

    return Material(
      key: ValueKey('schedule-conflict-option-${course.id}'),
      color: selected ? ctx.chip : ctx.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => Navigator.pop(ctx, course.id),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: selected
                    ? ctx.ink.withValues(alpha: .35)
                    : ctx.line),
          ),
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                    color: selected ? ctx.ink : ctx.chip,
                    shape: BoxShape.circle),
                child: Icon(
                  selected ? Icons.push_pin_rounded : Icons.circle_outlined,
                  size: 13,
                  color: selected ? ctx.canvas : ctx.subtle,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(course.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: ctx.ink,
                            height: 1.25)),
                    infoRow(
                        Icons.schedule_rounded,
                        '时间',
                        '${course.weekdayLabel} '
                            '${formatMinutes(course.start)}–${formatMinutes(course.end)}'),
                    infoRow(Icons.room_outlined, '教室',
                        course.room.isEmpty ? '未填' : course.room),
                    infoRow(Icons.person_outline_rounded, '教师',
                        course.teacher.isEmpty ? '未填' : course.teacher),
                    infoRow(Icons.date_range_outlined, '周次', weeks),
                  ],
                ),
              ),
              if (selected)
                Padding(
                  padding: const EdgeInsets.only(left: 6, top: 2),
                  child: Icon(Icons.check_rounded, size: 16, color: ctx.ink),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _clusterCard(
    BuildContext context, {
    required _ConflictCluster cluster,
    required double dayColumnWidth,
    required ScheduleGridGeometry geometry,
    required Map<String, int> colorIndexOf,
  }) {
    final primary = _primaryFor(cluster);
    final rect = _cardRect(
      geometry.minuteToGridY(cluster.start, false),
      geometry.minuteToGridY(cluster.end, true),
      geometry.totalHeight,
    );
    final conflictCount = cluster.courses.length - 1;
    return Positioned(
      left: _axisWidth + (cluster.weekday - 1) * dayColumnWidth + 1,
      width: math.max(1.0, dayColumnWidth - 2),
      top: rect.top,
      height: rect.height,
      child: _CourseBlock(
        key: ValueKey('schedule-course-${primary.id}'),
        course: primary,
        colorIndex: colorIndexOf[courseLabel(primary.name)] ?? 0,
        conflictCount: conflictCount,
        badgeKey: conflictCount > 0
            ? ValueKey('schedule-conflict-badge-${cluster.key}')
            : null,
        onTap: conflictCount > 0
            ? () => _showConflictSheet(context, cluster, primary)
            : () => _showCourseDetail(context, primary),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_courses.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Center(
          child: Text('本周没有课',
              style: TextStyle(color: context.subtle)),
        ),
      );
    }
    final today = DateTime.now();
    final sm = widget.startMonday;
    final monday = sm == null
        ? DateTime(today.year, today.month, today.day - today.weekday + 1)
        : DateTime(sm.year, sm.month, sm.day);
    final weekMonday =
        monday.add(Duration(days: sm == null ? 0 : ((widget.week ?? 1) - 1) * 7));
    bool isToday(int weekday) {
      final d = weekMonday.add(Duration(days: weekday - 1));
      return d.year == today.year &&
          d.month == today.month &&
          d.day == today.day;
    }

    final byDay = <int, List<ScheduleCourse>>{};
    for (final c in _courses) {
      byDay.putIfAbsent(c.weekday, () => []).add(c);
    }
    final clustersByDay = <int, List<_ConflictCluster>>{
      for (final entry in byDay.entries)
        entry.key: _conflictClustersForDay(entry.key, entry.value),
    };
    // 颜色按课程第一次出现的顺序分配，同一门课固定一个低饱和莫兰迪色。
    final colorIndexOf = _buildColorIndexOf(_allCourses);
    final periods = _periods;

    return LayoutBuilder(
      builder: (context, constraints) {
        if (periods.isEmpty) {
          return Center(
            child: Text('暂无作息时间表',
                style: TextStyle(color: context.subtle)),
          );
        }
        final availableWidth =
            math.max(1.0, constraints.maxWidth - _axisWidth);
        final fitWidth = availableWidth / 7;
        final dayColumnWidth = fitWidth >= 76
            ? fitWidth
            : (availableWidth / 5).clamp(60.0, 76.0);
        final hasNoonGap = periods.length > 4;
        final hasEveningGap = periods.length > 8;
        final totalGap =
            ((hasNoonGap ? 1 : 0) + (hasEveningGap ? 1 : 0)) * _sectionGap;
        final minGridHeight = periods.length * _minPeriodHeight + totalGap;
        final viewportHeight = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : minGridHeight + _headerHeight + _bottomPadding;
        final fitGridHeight =
            (viewportHeight - _headerHeight - 20).clamp(0.0, double.infinity);
        // 大窗自适应撑满；矮窗保底每节 _minPeriodHeight，超出部分纵向滚动。
        final gridHeight = math.max(fitGridHeight, minGridHeight);
        final periodHeight = (gridHeight - totalGap) / periods.length;
        final geometry = ScheduleGridGeometry(
          periods: periods,
          periodHeight: periodHeight,
          sectionGap: _sectionGap,
        );

        final grid = SizedBox(
          width: _axisWidth + dayColumnWidth * 7,
          height: _headerHeight + gridHeight + _bottomPadding,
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
                                color: context.ink,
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
                                          ? context.canvas
                                          : context.ink)),
                              Text(
                                '${weekMonday.add(Duration(days: d - 1)).month}/'
                                '${weekMonday.add(Duration(days: d - 1)).day}',
                                style: TextStyle(
                                    fontSize: 10,
                                    color: isToday(d)
                                        ? context.canvas.withValues(alpha: .78)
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
                height: gridHeight,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (var i = 0; i < periods.length; i++)
                      Positioned(
                        left: 0,
                        right: 0,
                        top: geometry.periodTop(i),
                        height: periodHeight,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: _axisWidth,
                              height: periodHeight,
                              child: Padding(
                                padding:
                                    const EdgeInsets.only(top: 3, right: 4),
                                child: Align(
                                  alignment: Alignment.topRight,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.topRight,
                                    child: Text(
                                      '${i + 1}\n'
                                      '${formatMinutes(periods[i].$1)}\n'
                                      '${formatMinutes(periods[i].$2)}',
                                      textAlign: TextAlign.right,
                                      style: TextStyle(
                                          fontSize: 11,
                                          height: 1.06,
                                          color: context.subtle),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            Expanded(
                              child: Align(
                                alignment: Alignment.topCenter,
                                child: Divider(
                                    height: 1,
                                    thickness: 1,
                                    color: context.line),
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (hasNoonGap)
                      Positioned(
                        key: const ValueKey('schedule-gap-4'),
                        top: geometry.periodBottom(3),
                        left: 0,
                        right: 0,
                        height: _sectionGap,
                        child: const SizedBox.expand(),
                      ),
                    if (hasEveningGap)
                      Positioned(
                        key: const ValueKey('schedule-gap-8'),
                        top: geometry.periodBottom(7),
                        left: 0,
                        right: 0,
                        height: _sectionGap,
                        child: const SizedBox.expand(),
                      ),
                    for (var d = 0; d <= 7; d++)
                      Positioned(
                        left: _axisWidth + d * dayColumnWidth,
                        top: 0,
                        height: gridHeight,
                        child: Container(
                            width: .5,
                            color: context.line.withValues(alpha: .35)),
                      ),
                    for (var d = 1; d <= 7; d++)
                      for (final cluster
                          in clustersByDay[d] ?? const <_ConflictCluster>[])
                        _clusterCard(
                          context,
                          cluster: cluster,
                          dayColumnWidth: dayColumnWidth,
                          geometry: geometry,
                          colorIndexOf: colorIndexOf,
                        ),
                  ],
                ),
              ),
              const SizedBox(height: _bottomPadding),
            ],
          ),
        );

        final needsVerticalScroll =
            _headerHeight + gridHeight + _bottomPadding > viewportHeight + .5;
        Widget scroller = grid;
        if (needsVerticalScroll) {
          scroller = SingleChildScrollView(
            key: const ValueKey('schedule-grid-vertical-scroll'),
            child: scroller,
          );
        }
        if (fitWidth < dayColumnWidth) {
          int? todayWeekday;
          for (var d = 1; d <= 7; d++) {
            if (isToday(d)) {
              todayWeekday = d;
              break;
            }
          }
          final maxScroll = math.max(
              0.0, _axisWidth + dayColumnWidth * 7 - constraints.maxWidth);
          final targetOffset = todayWeekday != null &&
                  _axisWidth + todayWeekday * dayColumnWidth >
                      constraints.maxWidth
              ? (_axisWidth + todayWeekday * dayColumnWidth -
                      constraints.maxWidth)
                  .clamp(0.0, maxScroll)
              : 0.0;
          if (_hScroll == null) {
            _hScroll = ScrollController(initialScrollOffset: targetOffset);
            _hScrollAlignedWeek = widget.week;
          } else if (_hScrollAlignedWeek != widget.week) {
            _hScrollAlignedWeek = widget.week;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || _hScroll == null || !_hScroll!.hasClients) return;
              _hScroll!.jumpTo(targetOffset.clamp(
                  0.0, _hScroll!.position.maxScrollExtent));
            });
          }
          scroller = ListView(
            key: const ValueKey('schedule-grid-horizontal-scroll'),
            controller: _hScroll,
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.zero,
            children: [scroller],
          );
        }
        return MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.12,
          child: scroller,
        );
      },
    );
  }
}

/// 单门无冲突课程的详情面板。
Future<void> _showCourseDetail(
    BuildContext context, ScheduleCourse course) async {
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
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
                Expanded(
                  child: Text(
                      '${course.weekdayLabel} ${formatMinutes(course.start)}'
                      '–${formatMinutes(course.end)}',
                      style: TextStyle(fontSize: 13.5, color: ctx.ink)),
                ),
              ],
            ),
            if (course.room.isNotEmpty) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(Icons.room_outlined, size: 16, color: ctx.subtle),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(course.room,
                        style: TextStyle(fontSize: 13.5, color: ctx.ink)),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.date_range_outlined, size: 16, color: ctx.subtle),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                      '周次 ${course.weeks.isEmpty ? '每周' : course.weeks.join('、')}',
                      style: TextStyle(fontSize: 13.5, color: ctx.ink)),
                ),
              ],
            ),
            if (course.note.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(course.note,
                  style: TextStyle(fontSize: 13.5, color: ctx.ink)),
            ],
            if (course.teacher.isNotEmpty) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(Icons.person_outline_rounded,
                      size: 16, color: ctx.subtle),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(course.teacher,
                        style: TextStyle(fontSize: 13.5, color: ctx.ink)),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

/// 网格里的单门课色块：纯平低饱和莫兰迪色块，颜色按课程第一次出现的顺序分配
/// （colorIndex 由 _WeekGrid 统一算好传进来），同一门课固定一个颜色。
///
/// 三要素硬锁定：顶部课程名、紧贴底部教室、教室正上方小一号教师；窄卡长课名
/// 自动省略为单行，绝不挤压底部教师 / 教室两行。
/// 撞课组时右上角显示 `+N` 高对比单色徽标，点卡片或徽标由调用方打开重叠面板。
class _CourseBlock extends StatelessWidget {
  const _CourseBlock({
    super.key,
    required this.course,
    required this.colorIndex,
    required this.onTap,
    this.conflictCount = 0,
    this.badgeKey,
  });

  final ScheduleCourse course;
  final int colorIndex;
  final VoidCallback onTap;

  /// 撞课组里「其余课程」的数量：0 表示无冲突；>0 时右上角显示 `+N`。
  final int conflictCount;
  final Key? badgeKey;

  static const _palette = [
    Color(0xff7d8e9c),
    Color(0xff8b8077),
    Color(0xff7e8e7a),
    Color(0xff948279),
    Color(0xff847e96),
    Color(0xff778b90),
    Color(0xff908773),
    Color(0xff8c7d84),
    Color(0xff7b8a80),
    Color(0xff958b7c),
    Color(0xff7f8694),
    Color(0xff8a8a75),
  ];

  @override
  Widget build(BuildContext context) {
    final base = _palette[colorIndex % _palette.length];
    final fill = context.isDark
        ? Color.alphaBlend(base.withValues(alpha: .58), const Color(0xff1e1e1d))
        : base;
    final hasConflict = conflictCount > 0;
    return Semantics(
      button: true,
      label: '${course.name} ${course.teacher} ${course.room}'
          '${hasConflict ? ' 另有 $conflictCount 门重叠课程' : ''}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Stack(
            children: [
              Positioned.fill(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(5, 3, 5, 3),
                  child: LayoutBuilder(builder: (context, b) {
                    final title = courseLabel(course.name);
                    final teacher = sanitizeTeacher(course.teacher);
                    final room = roomLabel(course.room);
                    final compact = b.maxWidth < 80;
                    final h = b.maxHeight;
                    final titleWidth = math.max(
                        1.0, b.maxWidth - (hasConflict ? 20.0 : 0.0));
                    double titleSize = compact
                        ? (h / 4.2).clamp(8.8, 10.8)
                        : (h / 4.2).clamp(10.0, 12.5);
                    double teacherSize = compact
                        ? (titleSize * 0.82).clamp(7.5, 9.0)
                        : (titleSize * 0.86).clamp(8.8, 10.5);
                    double roomSize = compact
                        ? (titleSize * 0.86).clamp(8.0, 9.5)
                        : (titleSize * 0.90).clamp(9.2, 11.0);
                    // 非标准短课（如落在午休带里的 12:50-14:20）高度很矮，
                    // 按可用高度重新分配字号，三要素仍全部保留且不溢出。
                    if (h < 42) {
                      final lines = (title.isEmpty ? 0 : 1) +
                          (teacher.isEmpty ? 0 : 1) +
                          (room.isEmpty ? 0 : 1);
                      final lineH = h / math.max(1, lines);
                      titleSize = (lineH / 1.15 * 0.94)
                          .clamp(5.0, math.min(titleSize, 9.6));
                      teacherSize = (titleSize * 0.84)
                          .clamp(4.6, math.min(teacherSize, 8.6));
                      roomSize = (titleSize * 0.90)
                          .clamp(4.8, math.min(roomSize, 9.0));
                    }
                    final titleStyle = TextStyle(
                      height: 1.15,
                      color: Colors.white,
                      fontSize: titleSize,
                      fontWeight: FontWeight.w700,
                    );
                    final teacherLineH =
                        teacher.isEmpty ? 0.0 : teacherSize * 1.15;
                    final roomLineH = room.isEmpty ? 0.0 : roomSize * 1.15;
                    final availTitleH = (h - teacherLineH - roomLineH - 1)
                        .clamp(0.0, h);
                    var titleMaxLines = 2;
                    if (availTitleH < titleSize * 1.15 * 2) {
                      titleMaxLines = 1;
                    } else if (title.isNotEmpty) {
                      final tp = TextPainter(
                        text: TextSpan(text: title, style: titleStyle),
                        maxLines: 2,
                        textDirection: TextDirection.ltr,
                      )..layout(maxWidth: titleWidth);
                      if (tp.didExceedMaxLines) titleMaxLines = 1;
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (title.isNotEmpty)
                          Expanded(
                            child: Align(
                              alignment: Alignment.topLeft,
                              child: Padding(
                                padding: EdgeInsets.only(
                                    right: hasConflict ? 20 : 0),
                                child: Text(
                                  title,
                                  maxLines: titleMaxLines,
                                  overflow: TextOverflow.ellipsis,
                                  textScaler: TextScaler.noScaling,
                                  style: titleStyle,
                                ),
                              ),
                            ),
                          )
                        else
                          const Spacer(),
                        if (teacher.isNotEmpty || room.isNotEmpty)
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (teacher.isNotEmpty)
                                Text(
                                  teacher,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textScaler: TextScaler.noScaling,
                                  style: TextStyle(
                                    height: 1.15,
                                    color: const Color(0xffe2e2de),
                                    fontSize: teacherSize,
                                    fontWeight: FontWeight.w400,
                                  ),
                                ),
                              if (room.isNotEmpty)
                                Text(
                                  room,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textScaler: TextScaler.noScaling,
                                  style: TextStyle(
                                    height: 1.15,
                                    color: const Color(0xfff0f0ec),
                                    fontSize: roomSize,
                                    fontWeight: FontWeight.w400,
                                  ),
                                ),
                            ],
                          ),
                      ],
                    );
                  }),
                ),
              ),
              if (hasConflict)
                Positioned(
                  top: 2,
                  right: 2,
                  child: GestureDetector(
                    key: badgeKey,
                    behavior: HitTestBehavior.opaque,
                    onTap: onTap,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: context.isDark
                            ? Colors.white
                            : const Color(0xff101010),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '+$conflictCount',
                        textScaler: TextScaler.noScaling,
                        style: TextStyle(
                          fontSize: 10,
                          height: 1.1,
                          fontWeight: FontWeight.w700,
                          color: context.isDark
                              ? const Color(0xff101010)
                              : Colors.white,
                        ),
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
}
