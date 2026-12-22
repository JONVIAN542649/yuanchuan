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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('defaultDisplayWeek 与 inferFallbackSemester 边界准确', () {
    final start = DateTime(2026, 8, 31);
    expect(defaultDisplayWeek(DateTime(2026, 8, 25), start, 20), 1);
    expect(defaultDisplayWeek(DateTime(2026, 12, 22), start, 20), 17);
    expect(defaultDisplayWeek(DateTime(2026, 12, 20, 19, 59), start, 20), 16);
    expect(defaultDisplayWeek(DateTime(2026, 12, 20, 20, 0), start, 20), 17);
    expect(defaultDisplayWeek(DateTime(2027, 3, 1), start, 20), 20);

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

    await tester.tap(find.text('上一周'));
    await tester.pumpAndSettle();
    expect(find.text('第 16 周'), findsOneWidget);

    await tester.tap(find.text('回到本周'));
    await tester.pumpAndSettle();
    expect(find.text('第 17 周 · 本周'), findsOneWidget);
    expect(find.textContaining('当前周'), findsNothing);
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
}
