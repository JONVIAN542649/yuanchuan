// v0.29 模块六回归测试：
// 1. 固定节次网格：含 12:50–14:20 午间非标课时，标准 1–2 / 3–4 / 5–6 节高度与
//    无非标课时完全一致（误差 < 1px），非标课自身可见且高度 > 0；分段坐标映射
//    覆盖精确锚点、节内插值、午休带插值与越界夹紧。
// 2. 撞课冲突组：2 门重叠课程只画一张完整单列宽卡片 + `+N` 徽标；点开面板列出
//    全部课程详情（课名/时间/教室/教师/周次），可切换正面显示课程。
// 3. 非本周一键「回到本周」。
// 4. 手机窄屏 390×844 下长课名省略、三要素保留、撞课面板与切周零 RenderFlex 溢出。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/schedule_models.dart';
import 'package:local_file_drop/pages/schedule_page.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/edu_import.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<AppState> _makeAppState() async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final app = AppState();
  final identity = await DeviceIdentity.generate('测试电脑');
  app.identityService.identity = identity;
  final scheduleStore = ScheduleStore(localDeviceId: identity.id);
  await scheduleStore.load();
  await app.pluginRegistry.load();
  await app.anyConfig.load();
  await app.anySessions.load();
  await app.draftStore.load();
  final manager = TransferManager(
    identity: identity,
    gateway: app.gateway,
    deviceStore: app.deviceStore,
    endpointFor: (_) => null,
    authorize: (_) async => false,
    readSchedule: (_) => scheduleStore.payload(),
    applySchedule: (peer, data) => scheduleStore.merge(peer, data),
  );
  final chatStore = ChatStore(transferManager: manager);
  await chatStore.load();
  app.attachTestStores(
    transferManager: manager,
    chatStore: chatStore,
    scheduleStore: scheduleStore,
  );
  return app;
}

SemesterMeta _semester() => SemesterMeta(
      name: '2026-2027 第1学期',
      startMonday: DateTime(2026, 8, 31),
      totalWeeks: 20,
    );

Future<AppState> _appWithCourses(List<ScheduleCourse> courses) async {
  final app = await _makeAppState();
  await app.scheduleStore.importBundle(ScheduleImportBundle(
    semester: _semester(),
    courses: courses,
  ));
  return app;
}

Finder _badgeFinder() => find.byWidgetPredicate((widget) {
      final key = widget.key;
      return key is ValueKey<String> &&
          key.value.startsWith('schedule-conflict-badge-');
    });

Finder _cardFinder(ScheduleCourse course) =>
    find.byKey(ValueKey('schedule-course-${course.id}'));

List<ScheduleCourse> _conflictOrder(List<ScheduleCourse> courses) =>
    List<ScheduleCourse>.of(courses)
      ..sort((a, b) {
        final byStart = a.start.compareTo(b.start);
        if (byStart != 0) return byStart;
        final byEnd = a.end.compareTo(b.end);
        if (byEnd != 0) return byEnd;
        return a.id.compareTo(b.id);
      });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ScheduleGridGeometry 固定等高分段映射：精确锚点、节内/午休带插值、越界夹紧', () {
    final periods = ScheduleStore.defaultPeriods;
    final geometry = ScheduleGridGeometry(periods: periods, periodHeight: 60);
    expect(geometry.periodCount, 11);
    expect(geometry.hasNoonGap, isTrue);
    expect(geometry.hasEveningGap, isTrue);
    expect(geometry.totalGap, 36);
    expect(geometry.totalHeight, 11 * 60 + 36);

    // 每节等高，午休 / 晚间分隔带只插入固定空白。
    for (var i = 0; i < periods.length; i++) {
      expect(geometry.periodBottom(i) - geometry.periodTop(i), closeTo(60, 1e-9));
    }
    expect(geometry.periodTop(0), 0);
    expect(geometry.periodBottom(0), 60);
    expect(geometry.periodBottom(3), 4 * 60);
    expect(geometry.periodTop(4), 4 * 60 + 18);
    expect(geometry.periodBottom(7), 8 * 60 + 18);
    expect(geometry.periodTop(8), 8 * 60 + 18 + 18);

    // 精确锚定某节开始 / 结束。
    expect(geometry.minuteToGridY(510, false), 0);
    expect(geometry.minuteToGridY(555, true), 60);
    expect(geometry.minuteToGridY(625, false), 2 * 60);
    expect(geometry.minuteToGridY(720, true), 4 * 60);

    // 节内线性插值：第 1 节 510-555，中点 532.5 在 30 处。
    expect(geometry.minuteToGridY(532, false),
        closeTo(22 / 45 * 60, 1e-6));

    // 午休带（12:00 结束 → 14:30 开始）在 18px 空白带内线性插值。
    final gapStart = geometry.minuteToGridY(720, true);
    final gapEnd = geometry.minuteToGridY(870, false);
    expect(gapEnd - gapStart, closeTo(18, 1e-9));
    expect(geometry.minuteToGridY(795, false),
        closeTo(gapStart + 9, 1e-9));
    final nonStdStart = geometry.minuteToGridY(770, false); // 12:50
    final nonStdEnd = geometry.minuteToGridY(860, true); // 14:20
    expect(nonStdStart, greaterThan(gapStart));
    expect(nonStdEnd, lessThan(gapEnd));
    expect(nonStdEnd - nonStdStart, closeTo(18 * 90 / 150, 1e-9));

    // 早于第 1 节 / 晚于最后一节安全夹紧，不越界。
    expect(geometry.minuteToGridY(0, false), 0);
    expect(geometry.minuteToGridY(480, false), 0);
    expect(geometry.minuteToGridY(1439, true), geometry.totalHeight);
    expect(geometry.minuteToGridY(1325, true), geometry.totalHeight);
  });

  testWidgets('非标准午间课不塌缩标准网格：1–2 / 3–4 / 5–6 节高度与无非标课时一致',
      (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final std12 = ScheduleCourse(
      name: '高等数学',
      weekday: 1,
      start: 510,
      end: 605,
      room: '莲4-101',
      teacher: '张老师',
      weeks: const [17],
    );
    final std34 = ScheduleCourse(
      name: '大学物理',
      weekday: 2,
      start: 625,
      end: 720,
      room: '莲4-102',
      teacher: '李老师',
      weeks: const [17],
    );
    final std56 = ScheduleCourse(
      name: '线性代数',
      weekday: 3,
      start: 870,
      end: 965,
      room: '莲4-103',
      teacher: '王老师',
      weeks: const [17],
    );
    final standard = [std12, std34, std56];
    final nonStandard = ScheduleCourse(
      name: '午间实训',
      weekday: 4,
      start: 770, // 12:50
      end: 860, // 14:20
      room: '实训楼-201',
      teacher: '赵老师',
      weeks: const [17],
    );

    Future<Map<String, Rect>> pumpAndMeasure(
        List<ScheduleCourse> courses) async {
      final app = await _appWithCourses(courses);
      addTearDown(app.dispose);
      await tester.pumpWidget(MaterialApp(
        home: SchedulePage(
          appState: app,
          now: () => DateTime(2026, 12, 22, 10, 0),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('第 17 周 · 本周'), findsOneWidget);
      expect(tester.takeException(), isNull);
      // 午休 / 晚间两段纯空白分隔带始终保留 18px。
      expect(
        tester.getSize(find.byKey(const ValueKey('schedule-gap-4'))).height,
        18.0,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('schedule-gap-8'))).height,
        18.0,
      );
      final rects = <String, Rect>{};
      for (final course in standard) {
        final finder = _cardFinder(course);
        expect(finder, findsOneWidget);
        rects[course.id] = tester.getRect(finder);
      }
      final noonFinder = _cardFinder(nonStandard);
      if (courses.any((c) => c.id == nonStandard.id)) {
        expect(noonFinder, findsOneWidget);
        final noonRect = tester.getRect(noonFinder);
        expect(noonRect.height, greaterThan(0));
        expect(noonRect.width, greaterThan(0));
        rects[nonStandard.id] = noonRect;
      } else {
        expect(noonFinder, findsNothing);
      }
      return rects;
    }

    final baseline = await pumpAndMeasure(standard);
    final withNonStandard = await pumpAndMeasure([...standard, nonStandard]);

    for (final course in standard) {
      final before = baseline[course.id]!;
      final after = withNonStandard[course.id]!;
      expect(after.height, closeTo(before.height, 1.0),
          reason: '${course.name} 网格高度不应被非标课时压缩');
      expect(after.width, closeTo(before.width, 0.01));
      expect(after.top, closeTo(before.top, 1.0));
    }
    final noonRect = withNonStandard[nonStandard.id]!;
    expect(noonRect.height, greaterThan(0));
    expect(noonRect.height, greaterThanOrEqualTo(20));
    // 非标课落在午休带内，位于第 3–4 节卡片与第 5–6 节卡片之间。
    expect(noonRect.top, greaterThan(withNonStandard[std34.id]!.top));
    expect(noonRect.top, lessThan(withNonStandard[std56.id]!.top));
  });

  testWidgets('同日重叠 2 门撞课：完整单列宽、+1 徽标、面板详情与置顶切换', (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dataStructure = ScheduleCourse(
      name: '数据结构',
      weekday: 2,
      start: 625,
      end: 720,
      room: '莲4-201',
      teacher: '陈老师',
      weeks: const [1, 17],
    );
    final operatingSystem = ScheduleCourse(
      name: '操作系统',
      weekday: 2,
      start: 625,
      end: 720,
      room: '莲4-202',
      teacher: '刘老师',
      weeks: const [1, 17],
    );
    final single = ScheduleCourse(
      name: '大学英语',
      weekday: 5,
      start: 625,
      end: 720,
      room: '莲4-203',
      teacher: '周老师',
      weeks: const [17],
    );

    final app = await _appWithCourses([dataStructure, operatingSystem, single]);
    addTearDown(app.dispose);
    await tester.pumpWidget(MaterialApp(
      home: SchedulePage(
        appState: app,
        now: () => DateTime(2026, 12, 22, 10, 0),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final ordered = _conflictOrder([dataStructure, operatingSystem]);
    final front = ordered.first;
    final other = ordered.last;

    // 撞课组只渲染当前置顶的一张卡，且保持完整单列宽（与单门课列宽一致，未劈半）。
    expect(_cardFinder(front), findsOneWidget);
    expect(_cardFinder(other), findsNothing);
    final singleWidth = tester.getSize(_cardFinder(single)).width;
    final conflictSize = tester.getSize(_cardFinder(front));
    expect(conflictSize.width, closeTo(singleWidth, 0.01));
    expect(conflictSize.width, greaterThan(singleWidth / 2));
    expect(conflictSize.height, greaterThan(0));

    // `+1` 冲突徽标与正面三要素。
    expect(_badgeFinder(), findsOneWidget);
    expect(find.text('+1'), findsOneWidget);
    expect(find.text(front.name), findsOneWidget);
    expect(find.text(front.room), findsOneWidget);
    expect(find.text(front.teacher), findsOneWidget);
    expect(find.text(other.name), findsNothing);
    expect(find.text(other.room), findsNothing);

    // 点 `+1` 徽标弹出重叠课程面板：列出两门课的时间 / 教室 / 教师 / 周次。
    await tester.tap(_badgeFinder());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('重叠课程 · 2 门'), findsOneWidget);
    for (final course in ordered) {
      final option = find.byKey(ValueKey('schedule-conflict-option-${course.id}'));
      expect(option, findsOneWidget);
      expect(find.descendant(of: option, matching: find.text(course.name)),
          findsOneWidget);
      expect(
          find.descendant(
              of: option, matching: find.text(course.room)),
          findsOneWidget);
      expect(
          find.descendant(
              of: option, matching: find.text(course.teacher)),
          findsOneWidget);
      expect(
          find.descendant(
              of: option, matching: find.textContaining('10:25')),
          findsOneWidget);
      expect(
          find.descendant(
              of: option, matching: find.text('1、17')),
          findsOneWidget);
    }

    // 点选另一门课，置顶切到正面：卡片宽度、徽标保持不变，内容切换。
    await tester.tap(
        find.byKey(ValueKey('schedule-conflict-option-${other.id}')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(_cardFinder(other), findsOneWidget);
    expect(_cardFinder(front), findsNothing);
    expect(find.text(other.name), findsOneWidget);
    expect(find.text(other.room), findsOneWidget);
    expect(find.text(other.teacher), findsOneWidget);
    expect(find.text(front.name), findsNothing);
    expect(_badgeFinder(), findsOneWidget);
    expect(find.text('+1'), findsOneWidget);
    final switchedSize = tester.getSize(_cardFinder(other));
    expect(switchedSize.width, closeTo(singleWidth, 0.01));
    expect(switchedSize.height, closeTo(conflictSize.height, 0.01));

    // 点卡片本体也能再次打开面板并切回原课程。
    await tester.tap(_cardFinder(other));
    await tester.pumpAndSettle();
    expect(find.text('重叠课程 · 2 门'), findsOneWidget);
    await tester.tap(
        find.byKey(ValueKey('schedule-conflict-option-${front.id}')));
    await tester.pumpAndSettle();
    expect(_cardFinder(front), findsOneWidget);
    expect(find.text(front.name), findsOneWidget);
    expect(find.text(other.name), findsNothing);

    // 单门无冲突课程点击仍直接打开课程详情面板。
    await tester.tap(_cardFinder(single));
    await tester.pumpAndSettle();
    expect(find.text('重叠课程 · 2 门'), findsNothing);
    expect(find.text('大学英语'), findsWidgets);
    expect(find.text('周老师'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('非本周切回「回到本周」：第 16 周一键归位第 17 周 · 本周', (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final app = await _appWithCourses([
      ScheduleCourse(
        name: '编译原理',
        weekday: 2,
        start: 510,
        end: 605,
        room: '莲4-205',
        teacher: '吴老师',
        weeks: List.generate(18, (i) => i + 1),
      ),
    ]);
    addTearDown(app.dispose);
    await tester.pumpWidget(MaterialApp(
      home: SchedulePage(
        appState: app,
        now: () => DateTime(2026, 12, 22, 10, 0),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('第 17 周 · 本周'), findsOneWidget);
    expect(find.text('回到本周'), findsNothing);

    await tester.tap(find.text('上一周'));
    await tester.pumpAndSettle();
    expect(find.text('第 16 周'), findsOneWidget);
    expect(find.text('回到本周'), findsOneWidget);

    await tester.tap(find.text('回到本周'));
    await tester.pumpAndSettle();
    expect(find.text('第 17 周 · 本周'), findsOneWidget);
    expect(find.text('回到本周'), findsNothing);
    expect(find.textContaining('当前周'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机窄屏 390×844：长课名省略、三要素保留、撞课与面板零溢出', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const longName = '大数据技术原理与高等工程导论综合实战';
    final longCourse = ScheduleCourse(
      name: longName,
      weekday: 1,
      start: 510,
      end: 605,
      room: '莲4-511',
      teacher: '郝振',
      weeks: const [17],
    );
    final conflictA = ScheduleCourse(
      name: '数据结构',
      weekday: 2,
      start: 625,
      end: 720,
      room: '莲4-201',
      teacher: '陈老师',
      weeks: const [17],
    );
    final conflictB = ScheduleCourse(
      name: '操作系统',
      weekday: 2,
      start: 625,
      end: 720,
      room: '莲4-202',
      teacher: '刘老师',
      weeks: const [17],
    );
    final noon = ScheduleCourse(
      name: '午间实训',
      weekday: 3,
      start: 770,
      end: 860,
      room: '实训楼-201',
      teacher: '赵老师',
      weeks: const [17],
    );

    final app =
        await _appWithCourses([longCourse, conflictA, conflictB, noon]);
    addTearDown(app.dispose);
    await tester.pumpWidget(MaterialApp(
      home: SchedulePage(
        appState: app,
        now: () => DateTime(2026, 12, 22, 10, 0),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('第 17 周 · 本周'), findsOneWidget);

    // 窄卡长课名省略为单行，不挤压底部教师 / 教室。
    final longTitle = find.text(longName);
    expect(longTitle, findsOneWidget);
    final titleWidget = tester.widget<Text>(longTitle);
    expect(titleWidget.maxLines, 1);
    expect(titleWidget.overflow, TextOverflow.ellipsis);
    expect(find.text('郝振'), findsOneWidget);
    expect(find.text('莲4-511'), findsOneWidget);

    // 午间非标课在窄屏上同样可见且高度 > 0。
    final noonFinder = _cardFinder(noon);
    expect(noonFinder, findsOneWidget);
    expect(tester.getSize(noonFinder).height, greaterThan(0));

    // 撞课卡片带 `+1` 徽标，点开面板与切换置顶均无溢出。
    expect(_badgeFinder(), findsOneWidget);
    expect(find.text('+1'), findsOneWidget);
    await tester.tap(_badgeFinder());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('重叠课程 · 2 门'), findsOneWidget);

    final ordered = _conflictOrder([conflictA, conflictB]);
    await tester.tap(
        find.byKey(ValueKey('schedule-conflict-option-${ordered.last.id}')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(_cardFinder(ordered.last), findsOneWidget);
    expect(find.text(ordered.last.name), findsOneWidget);

    // 窄屏顶栏切周 + 回到本周也不产生 RenderFlex overflow。
    await tester.tap(find.byTooltip('上一周'));
    await tester.pumpAndSettle();
    expect(find.text('第 16 周'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('回到本周'));
    await tester.pumpAndSettle();
    expect(find.text('第 17 周 · 本周'), findsOneWidget);
    expect(find.text('回到本周'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
