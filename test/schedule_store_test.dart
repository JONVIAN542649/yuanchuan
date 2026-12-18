import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/schedule_models.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _sample = '''课程名,星期,开始时间,结束时间,教室
高等数学,周一,08:00,09:40,教三-201
大学英语,周一,10:00,11:40,外语楼-105
数据结构,周二,14:00,15:40,计算机楼-402
线性代数,周三,08:00,09:40,教三-108
大学物理,周四,16:00,17:40,理科楼-305
程序设计实验,周五,10:00,11:00,计算机楼-501
英语角,周六,09:00,10:30,外语楼-203
自习答疑,周日,19:00,20:30,图书馆-302
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('课表解析', () {
    test('标准 CSV：字段、时间、排序完整', () {
      final courses = ScheduleParser.parse(_sample);
      expect(courses, hasLength(8));
      final first = courses.first;
      expect(first.name, '高等数学');
      expect(first.weekday, 1);
      expect(first.start, 8 * 60);
      expect(first.end, 9 * 60 + 40);
      expect(first.room, '教三-201');
      expect(first.weekdayLabel, '周一');
      expect(first.timeLabel, '08:00–09:40');
      // 周一两门按开始时间排，随后周二…周日。
      expect(courses.map((c) => c.name).toList(), [
        '高等数学',
        '大学英语',
        '数据结构',
        '线性代数',
        '大学物理',
        '程序设计实验',
        '英语角',
        '自习答疑',
      ]);
    });

    test('仓库里的脱敏样例可以直接导入', () {
      final file = File('docs/schedule/sample-schedule.csv');
      expect(file.existsSync(), isTrue,
          reason: '示例文件 docs/schedule/sample-schedule.csv 应当随仓库提供');
      final courses = ScheduleParser.parse(file.readAsStringSync());
      expect(courses, hasLength(8));
      expect(courses.map((c) => c.weekday).toSet(), {1, 2, 3, 4, 5, 6, 7});
    });

    test('表头别名、英文表头、无表头、分号与 Tab 分隔都能解析', () {
      final english = ScheduleParser.parse(
          'Course,Weekday,Start,End,Room\nAlgorithms,Tue,8:00,9:40,B-101\n');
      expect(english.single.name, 'Algorithms');
      expect(english.single.weekday, 2);
      expect(english.single.start, 480);
      expect(english.single.room, 'B-101');

      final renamed = ScheduleParser.parse(
          '课程名称;星期几;上课时间;下课时间;上课地点\n物理;星期五;8点;9点30分;实验楼\n');
      expect(renamed.single.name, '物理');
      expect(renamed.single.weekday, 5);
      expect(renamed.single.start, 8 * 60);
      expect(renamed.single.end, 9 * 60 + 30);
      expect(renamed.single.room, '实验楼');

      final noHeader = ScheduleParser.parse('化学,周三,14:00,15:40,教二-301\n');
      expect(noHeader.single.name, '化学');
      expect(noHeader.single.weekday, 3);
      expect(noHeader.single.room, '教二-301');

      final tabbed =
          ScheduleParser.parse('课程名\t星期\t时间\t教室\n美术\t周四\t10:00~11:30\t艺术楼\n');
      expect(tabbed.single.name, '美术');
      expect(tabbed.single.weekday, 4);
      expect(tabbed.single.end, 11 * 60 + 30);
      expect(tabbed.single.room, '艺术楼');
    });

    test('双引号字段（含逗号）与空教室', () {
      final courses = ScheduleParser.parse(
          '课程名,星期,开始时间,结束时间,教室\n"数学, 进阶",周一,08:00,09:40,\n');
      expect(courses.single.name, '数学, 进阶');
      expect(courses.single.room, '');
    });

    test('星期与时间的各种写法', () {
      for (final entry in {
        '周一': 1,
        '星期一': 1,
        '礼拜一': 1,
        '1': 1,
        '一': 1,
        'Mon': 1,
        'monday': 1,
        '周日': 7,
        '星期日': 7,
        '礼拜天': 7,
        '7': 7,
        '日': 7,
        '天': 7,
        'sun': 7,
      }.entries) {
        expect(ScheduleParser.parseWeekday(entry.key), entry.value,
            reason: '星期写法 ${entry.key}');
      }
      expect(ScheduleParser.parseWeekday('周八'), isNull);
      expect(ScheduleParser.parseWeekday(''), isNull);

      expect(ScheduleParser.parseClock('8:00'), 480);
      expect(ScheduleParser.parseClock('08:00'), 480);
      expect(ScheduleParser.parseClock('08:00:00'), 480);
      expect(ScheduleParser.parseClock('8点'), 480);
      expect(ScheduleParser.parseClock('8点30分'), 510);
      expect(ScheduleParser.parseClock('24:00'), isNull);
      expect(ScheduleParser.parseClock('12:60'), isNull);
      expect(ScheduleParser.parseClock('上午'), isNull);

      expect(ScheduleParser.parseTimeRange('08:00-09:40'), (480, 580));
      expect(ScheduleParser.parseTimeRange('8:00 至 9:40'), (480, 580));
      expect(ScheduleParser.parseTimeRange('8:00～9:40'), (480, 580));
      expect(ScheduleParser.parseTimeRange('8:00'), isNull);
    });

    test('同一份文件里重复的行只保留一条', () {
      final courses =
          ScheduleParser.parse('$_sample高等数学,周一,08:00,09:40,教三-201\n');
      expect(courses.where((c) => c.name == '高等数学'), hasLength(1));
      expect(courses, hasLength(8));
    });

    test('任意一行不合法整份拒绝，并指出是第几行', () {
      expect(
        () => ScheduleParser.parse(
            '课程名,星期,开始时间,结束时间,教室\n合法课,周一,08:00,09:40,A\n,周二,10:00,11:00,B\n'),
        throwsA(isA<ScheduleImportException>()
            .having((e) => e.message, 'message', contains('第 3 行'))),
      );
      expect(
        () => ScheduleParser.parse(
            '课程名,星期,开始时间,结束时间,教室\n合法课,周一,08:00,09:40,A\n坏课,周八,10:00,11:00,B\n'),
        throwsA(isA<ScheduleImportException>().having((e) => e.message,
            'message', allOf(contains('第 3 行'), contains('周八')))),
      );
      expect(
        () =>
            ScheduleParser.parse('课程名,星期,开始时间,结束时间,教室\n坏课,周一,25:00,26:00,A\n'),
        throwsA(isA<ScheduleImportException>()
            .having((e) => e.message, 'message', contains('第 2 行'))),
      );
      expect(
        () =>
            ScheduleParser.parse('课程名,星期,开始时间,结束时间,教室\n倒置课,周一,10:00,09:00,A\n'),
        throwsA(isA<ScheduleImportException>().having((e) => e.message,
            'message', allOf(contains('第 2 行'), contains('不早于')))),
      );
      expect(
        () => ScheduleParser.parse('   \n\n  '),
        throwsA(isA<ScheduleImportException>()),
      );
      expect(
        () => ScheduleParser.parse('课程名,星期,开始时间,结束时间,教室\n'),
        throwsA(isA<ScheduleImportException>()),
      );
    });

    test('稳定 id 随内容派生，可跨端对齐', () {
      final a =
          ScheduleParser.parse('课程名,星期,开始时间,结束时间,教室\n数学,周一,08:00,09:40,A\n')
              .single;
      final b =
          ScheduleParser.parse('课程名,星期,开始时间,结束时间,教室\n 数学 ,周一,8:00,9:40,A \n')
              .single;
      expect(a.id, b.id);
      final c =
          ScheduleParser.parse('课程名,星期,开始时间,结束时间,教室\n数学,周一,08:00,09:40,B\n')
              .single;
      expect(a.id, isNot(c.id));
    });
  });

  group('课表存储', () {
    test('导入后持久化，重启（新实例）仍能读到原数据与版本', () async {
      SharedPreferences.setMockInitialValues({});
      final store = ScheduleStore(localDeviceId: 'phone');
      await store.load();
      expect(store.isEmpty, isTrue);
      expect(store.revision, isEmpty);
      final result = await store.importText(_sample);
      expect(result.total, 8);
      expect(result.added, 8);
      expect(result.removed, 0);
      expect(result.unchanged, 0);
      final revision = store.revision;
      expect(revision, endsWith(':phone'));
      store.dispose();

      final restarted = ScheduleStore(localDeviceId: 'phone');
      await restarted.load();
      expect(restarted.courses, hasLength(8));
      expect(restarted.revision, revision);
      expect(restarted.contentDigest, isNotEmpty);
      expect(
          restarted.upcoming(DateTime(2026, 12, 17)).today.single.name, '大学物理');
      restarted.dispose();
    });

    test('重复导入同一份文件不堆重复记录', () async {
      SharedPreferences.setMockInitialValues({});
      final store = ScheduleStore(localDeviceId: 'phone');
      await store.load();
      await store.importText(_sample);
      final before = store.courses.map((c) => c.id).toList();
      final second = await store.importText(_sample);
      expect(second.total, 8);
      expect(second.added, 0);
      expect(second.removed, 0);
      expect(second.unchanged, 8);
      expect(store.courses, hasLength(8));
      expect(store.courses.map((c) => c.id).toList(), before);
      store.dispose();
    });

    test('导入失败不覆盖旧课表，也不改变版本', () async {
      SharedPreferences.setMockInitialValues({});
      final store = ScheduleStore(localDeviceId: 'phone');
      await store.load();
      await store.importText(_sample);
      final revision = store.revision;
      final before = store.courses.map((c) => c.toJson()).toList();

      await expectLater(
        () => store.importText(
            '课程名,星期,开始时间,结束时间,教室\n新来的课,周一,08:00,09:40,R\n坏行,周九,10:00,11:00,R\n'),
        throwsA(isA<ScheduleImportException>()),
      );
      expect(store.courses.map((c) => c.toJson()).toList(), before);
      expect(store.revision, revision);

      await expectLater(
        () => store.importText(''),
        throwsA(isA<ScheduleImportException>()),
      );
      expect(store.courses, hasLength(8));
      expect(store.revision, revision);
      store.dispose();

      final restarted = ScheduleStore(localDeviceId: 'phone');
      await restarted.load();
      expect(restarted.courses, hasLength(8));
      expect(restarted.revision, revision);
      restarted.dispose();
    });

    test('清空课表保留「主动清空」标记并递增版本', () async {
      SharedPreferences.setMockInitialValues({});
      final store = ScheduleStore(localDeviceId: 'phone');
      await store.load();
      await store.importText(_sample);
      final before = store.revision;
      await store.clear();
      expect(store.isEmpty, isTrue);
      expect(store.cleared, isTrue);
      expect(store.revision.compareTo(before), greaterThan(0));
      store.dispose();

      final restarted = ScheduleStore(localDeviceId: 'phone');
      await restarted.load();
      expect(restarted.courses, isEmpty);
      expect(restarted.cleared, isTrue);
      expect(restarted.revision, isNotEmpty);
      restarted.dispose();
    });

    test('今天 / 明天：按时间排序、空日明确、周日跨到周一', () async {
      SharedPreferences.setMockInitialValues({});
      final store = ScheduleStore(localDeviceId: 'phone');
      await store.load();
      await store.seedCourses([
        // 故意乱序放。
        ScheduleCourse(
            name: '周五下午', weekday: 5, start: 16 * 60, end: 17 * 60, room: 'B'),
        ScheduleCourse(
            name: '周四晚课',
            weekday: 4,
            start: 19 * 60,
            end: 20 * 60 + 30,
            room: 'C'),
        ScheduleCourse(
            name: '周四早课',
            weekday: 4,
            start: 8 * 60,
            end: 9 * 60 + 40,
            room: 'A'),
        ScheduleCourse(
            name: '周一早课',
            weekday: 1,
            start: 8 * 60,
            end: 9 * 60 + 40,
            room: 'D'),
      ]);

      // 2026-12-17 是周四。
      final thursday = store.upcoming(DateTime(2026, 12, 17, 9));
      expect(thursday.today.map((c) => c.name).toList(), ['周四早课', '周四晚课']);
      expect(thursday.tomorrow.map((c) => c.name).toList(), ['周五下午']);

      // 2026-12-18 周五：明天是周六，没有课。
      final friday = store.upcoming(DateTime(2026, 12, 18));
      expect(friday.today.map((c) => c.name).toList(), ['周五下午']);
      expect(friday.tomorrow, isEmpty);

      // 2026-12-20 周日：明天接周一。
      final sunday = store.upcoming(DateTime(2026, 12, 20));
      expect(sunday.today, isEmpty);
      expect(sunday.tomorrow.map((c) => c.name).toList(), ['周一早课']);

      // 本周按星期与时间排好。
      expect(store.thisWeek.map((c) => c.name).toList(),
          ['周一早课', '周四早课', '周四晚课', '周五下午']);
      store.dispose();
    });
  });

  group('双端合并', () {
    late ScheduleStore a;
    late ScheduleStore b;

    setUp(() async {
      // 不调用 load：内存态测试合并规则，不写 SharedPreferences。
      a = ScheduleStore(localDeviceId: 'A');
      b = ScheduleStore(localDeviceId: 'B');
      await a.seedCourses([
        ScheduleCourse(
            name: 'A的课', weekday: 1, start: 480, end: 580, room: 'A101'),
      ], revision: '000000000000000100:A');
      await b.seedCourses([
        ScheduleCourse(
            name: 'B的课', weekday: 2, start: 600, end: 700, room: 'B202'),
      ], revision: '000000000000000200:B');
    });

    tearDown(() {
      a.dispose();
      b.dispose();
    });

    test('更晚的 revision 胜出，败方有可解释提示', () async {
      // A（较旧）合并 B（较新）：采用 B，并说明是被对端覆盖。
      expect(await a.merge('B', b.payload()), isTrue);
      expect(a.courses.single.name, 'B的课');
      expect(a.revision, '000000000000000200:B');
      expect(a.lastMergeNote, contains('对端'));
      expect(a.isSyncedWith('B'), isTrue);

      // B 收到 A 合并后的同一份：摘要一致，不改数据、不产生覆盖提示。
      final noteBefore = b.lastMergeNote;
      expect(await b.merge('A', a.payload()), isFalse);
      expect(b.courses.single.name, 'B的课');
      expect(b.lastMergeNote, noteBefore);
      expect(b.isSyncedWith('A'), isTrue);
    });

    test('旧版本不会盖掉本地新版本', () async {
      expect(await b.merge('A', a.payload()), isFalse);
      expect(b.courses.single.name, 'B的课');
      expect(b.lastMergeNote, isNull);
      expect(b.isSyncedWith('A'), isFalse);
    });

    test('空数据没有 cleared 标记时不会覆盖有内容的课表', () async {
      final empty = ScheduleStore(localDeviceId: 'C');
      await empty.seedCourses(const [], revision: '000000000000000900:C');
      // seedCourses([]) 会把 cleared 设成 true；这里手工构造「空但没清空标记」。
      final payload = empty.payload()..['cleared'] = false;
      expect(await a.merge('C', payload), isFalse);
      expect(a.courses.single.name, 'A的课');
      expect(a.lastMergeNote, isNull);
      expect(a.isSyncedWith('C'), isFalse);
      empty.dispose();
    });

    test('明确清空且更晚的版本会清空对端，并写明原因', () async {
      final cleared = <String, dynamic>{
        'revision': '000000000000000900:B',
        'digest': 'whatever',
        'cleared': true,
        'courses': <dynamic>[],
      };
      expect(await a.merge('B', cleared), isTrue);
      expect(a.isEmpty, isTrue);
      expect(a.cleared, isTrue);
      expect(a.lastMergeNote, contains('清空'));
    });

    test('结构不合法或版本字段异常的载荷整份忽略', () async {
      final before = a.courses.single.name;
      expect(
          await a
              .merge('B', {'revision': '000000000000000900:B', 'courses': 'x'}),
          isFalse);
      expect(await a.merge('B', {'revision': 12, 'courses': []}), isFalse);
      expect(
          await a.merge('B', {
            'revision': '000000000000000900:B',
            'courses': [
              {'name': '坏课', 'weekday': 9, 'start': 0, 'end': 10, 'room': ''}
            ]
          }),
          isFalse);
      expect(await a.merge('B', {'revision': '000000000000000900:B'}), isFalse);
      expect(a.courses.single.name, before);
    });

    test('本地修改后版本严格递增，下一次才盖过对端', () async {
      await a.importText(_sample);
      final afterImport = a.revision;
      expect(afterImport.compareTo('000000000000000200:B'), greaterThan(0));
      expect(await b.merge('A', a.payload()), isTrue);
      expect(b.courses.map((c) => c.name), contains('高等数学'));
      expect(b.courses, hasLength(8));
    });
  });
}
