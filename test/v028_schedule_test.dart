import 'dart:convert';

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

Future<AppState> _makeAppState(
    {Map<String, Object>? initialPreferences}) async {
  SharedPreferences.setMockInitialValues(initialPreferences ?? {});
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('defaultDisplayWeek 与 inferFallbackSemester 边界准确', () {
    final start = DateTime(2026, 8, 31);
    expect(defaultDisplayWeek(DateTime(2026, 8, 25), start, 20), 1);
    expect(defaultDisplayWeek(DateTime(2026, 12, 22), start, 20), 17);
    expect(defaultDisplayWeek(DateTime(2026, 12, 20, 19, 59), start, 20), 16);
    expect(defaultDisplayWeek(DateTime(2026, 12, 20, 20, 0), start, 20), 17);
    expect(defaultDisplayWeek(DateTime(2027, 3, 1), start, 20), 20);

    // 「本周」按日期公式 clamp(floor((today - start) / 7) + 1, 1, totalWeeks)，
    // 不受周日 20:00 预览偏移影响。
    expect(currentTeachingWeek(DateTime(2026, 12, 20, 19, 59), start, 20), 16);
    expect(currentTeachingWeek(DateTime(2026, 12, 20, 20, 0), start, 20), 16);
    expect(currentTeachingWeek(DateTime(2026, 12, 21), start, 20), 17);
    expect(currentTeachingWeek(DateTime(2026, 8, 25), start, 20), 1);
    expect(currentTeachingWeek(DateTime(2027, 6, 1), start, 20), 20);

    final inferred = inferFallbackSemester(DateTime(2026, 12, 22), [
      ScheduleCourse(
        name: '高数',
        weekday: 1,
        start: 480,
        end: 575,
        room: '莲4-101',
        weeks: List.generate(18, (i) => i + 1),
      ),
    ]);
    expect(inferred.startMonday, DateTime(2026, 8, 31));
    expect(
      defaultDisplayWeek(
          DateTime(2026, 12, 22), inferred.startMonday, inferred.totalWeeks),
      17,
    );
  });

  test('merge 收到 semester: null 时保留本地学期；cleared: true 才清空', () async {
    SharedPreferences.setMockInitialValues({});
    final store = ScheduleStore(localDeviceId: 'dev-a');
    await store.load();
    final sem = SemesterMeta(
      name: '2026-2027 第1学期',
      startMonday: DateTime(2026, 8, 31),
      totalWeeks: 20,
    );
    await store.importBundle(ScheduleImportBundle(
      semester: sem,
      courses: [
        ScheduleCourse(
          name: '大学物理',
          weekday: 2,
          start: 510,
          end: 605,
          room: '莲4-112',
          weeks: [1, 17],
        ),
      ],
    ));

    final applied = await store.merge('dev-b', {
      'revision': '999999999999999999:dev-b',
      'digest': 'other',
      'cleared': false,
      'semester': null,
      'courses': [
        ScheduleCourse(
          name: '大学物理',
          weekday: 2,
          start: 510,
          end: 605,
          room: '莲4-112',
          weeks: [1, 17],
        ).toJson(),
      ],
    });
    expect(applied, isTrue);
    expect(store.semester?.startMonday, DateTime(2026, 8, 31));

    final reloaded = ScheduleStore(localDeviceId: 'dev-a');
    await reloaded.load();
    expect(reloaded.semester?.startMonday, DateTime(2026, 8, 31));

    await store.merge('dev-b', {
      'revision': '999999999999999999:dev-c',
      'digest': jsonEncode('cleared'),
      'cleared': true,
      'courses': const [],
    });
    expect(store.semester, isNull);
  });

  testWidgets('SchedulePage 有学期元数据时自动落在第 17 周 · 本周，且支持回到本周', (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final app = await _makeAppState();
    addTearDown(app.dispose);
    await app.scheduleStore.importBundle(ScheduleImportBundle(
      semester: SemesterMeta(
        name: '2026-2027 第1学期',
        startMonday: DateTime(2026, 8, 31),
        totalWeeks: 20,
      ),
      courses: [
        ScheduleCourse(
          name: '编译原理',
          weekday: 2,
          start: 510,
          end: 605,
          room: '莲4-205',
          weeks: List.generate(18, (i) => i + 1),
        ),
      ],
    ));

    await tester.pumpWidget(MaterialApp(
      home: SchedulePage(
        appState: app,
        now: () => DateTime(2026, 12, 22, 10, 0),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('第 17 周 · 本周'), findsOneWidget);
    expect(find.textContaining('当前周'), findsNothing);
    // 已在「本周」时顶栏不显示「回到本周」。
    expect(find.text('回到本周'), findsNothing);

    await tester.tap(find.text('上一周'));
    await tester.pumpAndSettle();
    expect(find.text('第 16 周'), findsOneWidget);
    // 顶栏唯一一个「回到本周」入口，正文不再重复渲染。
    expect(find.text('回到本周'), findsOneWidget);
    expect(find.byTooltip('回到本周'), findsOneWidget);
    expect(
      find.ancestor(
          of: find.text('回到本周'), matching: find.byType(AppBar)),
      findsOneWidget,
    );
    expect(find.textContaining('当前周'), findsNothing);

    await tester.tap(find.text('回到本周'));
    await tester.pumpAndSettle();
    expect(find.text('第 17 周 · 本周'), findsOneWidget);
    expect(find.text('回到本周'), findsNothing);
    expect(find.textContaining('当前周'), findsNothing);

    // 周选择弹窗中「本周」条目带明确标识（懒加载列表滚动到第 17 周）。
    await tester.tap(find.text('第 17 周 · 本周'));
    await tester.pumpAndSettle();
    final sheetList = find.descendant(
        of: find.byType(BottomSheet), matching: find.byType(ListView));
    expect(sheetList, findsOneWidget);
    final sheetScrollable = find.descendant(
        of: find.byType(BottomSheet), matching: find.byType(Scrollable));
    final position = tester.state<ScrollableState>(sheetScrollable).position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.textContaining('第 17 周（本周）·'), findsOneWidget);
    expect(find.textContaining('第 16 周（本周）'), findsNothing);
    expect(find.textContaining('当前周'), findsNothing);
    await tester.tap(find.textContaining('第 17 周（本周）·'));
    await tester.pumpAndSettle();
    expect(find.text('第 17 周 · 本周'), findsOneWidget);
    expect(find.text('回到本周'), findsNothing);
  });

  testWidgets('SchedulePage 缺失 semester 但有周次时仍自动定位第 17 周 · 本周', (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final app = await _makeAppState();
    addTearDown(app.dispose);
    await app.scheduleStore.importBundle(ScheduleImportBundle(
      courses: [
        ScheduleCourse(
          name: '操作系统',
          weekday: 2,
          start: 510,
          end: 605,
          room: '莲4-308',
          weeks: List.generate(18, (i) => i + 1),
        ),
      ],
    ));
    expect(app.scheduleStore.semester, isNull);

    await tester.pumpWidget(MaterialApp(
      home: SchedulePage(
        appState: app,
        now: () => DateTime(2026, 12, 22, 10, 0),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('第 17 周 · 本周'), findsOneWidget);
    expect(find.textContaining('当前周'), findsNothing);
  });

  test('推算学期起点缓存只存本机键，不写入 semester，重载后保持稳定', () async {
    final courses = [
      for (var i = 0; i < 27; i++)
        ScheduleCourse(
          name: '课程 $i',
          weekday: i % 5 + 1,
          start: 510,
          end: 605,
          room: '莲4-${100 + i}',
          weeks: List.generate(19, (j) => j + 1),
        ),
    ];
    SharedPreferences.setMockInitialValues({
      'local_file_drop.schedule.courses':
          jsonEncode([for (final c in courses) c.toJson()]),
      'local_file_drop.schedule.schema_version': 2,
    });

    final store = ScheduleStore(localDeviceId: 'dev-cache');
    await store.load();
    expect(store.semester, isNull);
    final start = store.inferredSemesterStartMonday;
    expect(start, isNotNull);
    expect(start!.weekday, DateTime.monday);
    expect(store.payload()['semester'], isNull);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('local_file_drop.schedule.semester'), isNull);
    expect(
        prefs.getString('local_file_drop.schedule.inferred_start_monday'),
        isNotNull);

    final reloaded = ScheduleStore(localDeviceId: 'dev-cache');
    await reloaded.load();
    expect(reloaded.semester, isNull);
    expect(reloaded.inferredSemesterStartMonday, start);

    // 手动设置的开学周一始终优先于推算缓存。
    await reloaded.setSemesterStartMonday(DateTime(2026, 9, 7));
    expect(reloaded.semester?.startMonday, DateTime(2026, 9, 7));
    expect(reloaded.inferredSemesterStartMonday, start);
  });

  testWidgets('冷启动无 semester 存储键（27 门课、最大 19 周）落在本周且锚点稳定、手动值优先',
      (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final courses = [
      for (var i = 0; i < 27; i++)
        ScheduleCourse(
          name: i == 26 ? '大数据技术原理综合实训' : '课程 $i',
          weekday: i % 5 + 1,
          start: 510,
          end: 605,
          room: '莲4-${100 + i}',
          weeks: i == 26
              ? [17, 18, 19]
              : List.generate(16, (j) => j + 1) + [17, 18, 19],
        ),
    ];
    // 直接模拟 shared_preferences.json 里只有 courses 等键、没有 semester 的形态。
    final app = await _makeAppState(initialPreferences: {
      'local_file_drop.schedule.courses':
          jsonEncode([for (final c in courses) c.toJson()]),
      'local_file_drop.schedule.schema_version': 2,
      'local_file_drop.schedule.revision': '123:dev-old',
      'local_file_drop.schedule.cleared': false,
    });
    addTearDown(app.dispose);
    expect(app.scheduleStore.semester, isNull);
    expect(app.scheduleStore.courses, hasLength(27));
    final start = app.scheduleStore.inferredSemesterStartMonday!;
    final now = DateTime(2026, 12, 23, 9, 0);
    final week = currentTeachingWeek(now, start, 20);
    expect(week, greaterThan(1));

    await tester.pumpWidget(MaterialApp(
      home: SchedulePage(appState: app, now: () => now),
    ));
    await tester.pumpAndSettle();

    expect(find.text('第 $week 周 · 本周'), findsOneWidget);
    expect(find.text('第 1 周'), findsNothing);
    expect(find.text('回到本周'), findsNothing);
    expect(find.textContaining('当前周'), findsNothing);

    // 后续日期推进复用同一个持久化锚点，不会随推算基准漂移。
    final later = now.add(const Duration(days: 7));
    final laterWeek = currentTeachingWeek(later, start, 20);
    await tester.pumpWidget(MaterialApp(
      home: SchedulePage(appState: app, now: () => later),
    ));
    await tester.pumpAndSettle();
    expect(find.text('第 $laterWeek 周 · 本周'), findsOneWidget);
    expect(find.textContaining('当前周'), findsNothing);

    // 手动设置开学日期后，即使存在推算缓存也永远以手动值为准。
    final manualStart = DateTime(2026, 9, 7);
    await app.scheduleStore.setSemesterStartMonday(manualStart);
    final manualWeek = currentTeachingWeek(now, manualStart, 20);
    await tester.pumpWidget(MaterialApp(
      home: SchedulePage(appState: app, now: () => now),
    ));
    await tester.pumpAndSettle();
    expect(find.text('第 $manualWeek 周 · 本周'), findsOneWidget);
    expect(manualWeek, isNot(week));
    expect(find.textContaining('当前周'), findsNothing);
  });

  testWidgets('课程最大周数小于推算周次时不退回第 1 周，顶栏一键回到本周',
      (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final app = await _makeAppState();
    addTearDown(app.dispose);
    // 最大周次只有 8 周，远小于 12 月下旬按 9/1 推算出的教学周。
    await app.scheduleStore.importBundle(ScheduleImportBundle(
      courses: [
        for (var i = 0; i < 10; i++)
          ScheduleCourse(
            name: '短学期课程 $i',
            weekday: i % 5 + 1,
            start: 510,
            end: 605,
            room: '莲4-${200 + i}',
            weeks: List.generate(8, (j) => j + 1),
          ),
      ],
    ));
    expect(app.scheduleStore.semester, isNull);

    final now = DateTime(2026, 12, 22, 10, 0);
    await tester.pumpWidget(MaterialApp(
      home: SchedulePage(appState: app, now: () => now),
    ));
    await tester.pumpAndSettle();

    final week = defaultDisplayWeek(
        now, app.scheduleStore.inferredSemesterStartMonday!, 20);
    expect(week, greaterThan(8));
    expect(find.text('第 $week 周 · 本周'), findsOneWidget);
    expect(find.text('第 1 周'), findsNothing);
    expect(find.text('回到本周'), findsNothing);

    await tester.tap(find.text('上一周'));
    await tester.pumpAndSettle();
    expect(find.text('第 ${week - 1} 周'), findsOneWidget);
    expect(find.text('回到本周'), findsOneWidget);
    await tester.tap(find.text('回到本周'));
    await tester.pumpAndSettle();
    expect(find.text('第 $week 周 · 本周'), findsOneWidget);
    expect(find.textContaining('当前周'), findsNothing);
  });

  testWidgets('手机窄屏顶栏「回到本周」可见可点且无布局溢出', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final app = await _makeAppState();
    addTearDown(app.dispose);
    await app.scheduleStore.importBundle(ScheduleImportBundle(
      semester: SemesterMeta(
        name: '2026-2027 第1学期',
        startMonday: DateTime(2026, 8, 31),
        totalWeeks: 20,
      ),
      courses: const [],
    ));
    await app.scheduleStore.seedCourses([
      ScheduleCourse(
        name: '编译原理',
        weekday: 2,
        start: 510,
        end: 605,
        room: '莲4-205',
        weeks: List.generate(18, (i) => i + 1),
      ),
    ]);

    await tester.pumpWidget(MaterialApp(
      home: SchedulePage(
        appState: app,
        now: () => DateTime(2026, 12, 22, 10, 0),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('第 17 周 · 本周'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('上一周'));
    await tester.pumpAndSettle();
    expect(find.text('第 16 周'), findsOneWidget);
    expect(find.text('回到本周'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('回到本周'));
    await tester.pumpAndSettle();
    expect(find.text('第 17 周 · 本周'), findsOneWidget);
    expect(find.text('回到本周'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('周日 20:00 保留提前预览提示，「回到本周」回到按日期算出的本周',
      (tester) async {
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final app = await _makeAppState();
    addTearDown(app.dispose);
    await app.scheduleStore.importBundle(ScheduleImportBundle(
      semester: SemesterMeta(
        name: '2026-2027 第1学期',
        startMonday: DateTime(2026, 8, 31),
        totalWeeks: 20,
      ),
      courses: [
        ScheduleCourse(
          name: '编译原理',
          weekday: 2,
          start: 510,
          end: 605,
          room: '莲4-205',
          weeks: List.generate(18, (i) => i + 1),
        ),
      ],
    ));

    await tester.pumpWidget(MaterialApp(
      home: SchedulePage(
        appState: app,
        now: () => DateTime(2026, 12, 20, 20, 30),
      ),
    ));
    await tester.pumpAndSettle();

    // 12/20 按日期属于第 16 周，周日 20:00 默认预览第 17 周，但不把预览周标成「本周」。
    expect(find.text('第 17 周'), findsOneWidget);
    expect(find.text('已提前预览下周'), findsOneWidget);
    expect(find.text('回到本周'), findsOneWidget);
    expect(
      find.ancestor(
          of: find.text('回到本周'), matching: find.byType(AppBar)),
      findsOneWidget,
    );

    await tester.tap(find.text('回到本周'));
    await tester.pumpAndSettle();
    expect(find.text('第 16 周 · 本周'), findsOneWidget);
    expect(find.text('已提前预览下周'), findsNothing);
    expect(find.text('回到本周'), findsNothing);
    expect(find.textContaining('当前周'), findsNothing);
  });
}
