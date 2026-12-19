import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/schedule_models.dart';
import 'package:local_file_drop/services/edu_import.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('defaultDisplayWeek：周一 00:00 本周、周日 19:59 本周、周日 20:00 自动切下一周、超总周数钳位', () {
    final start = DateTime(2026, 9, 7); // 周一
    expect(defaultDisplayWeek(DateTime(2026, 9, 7, 0, 0), start, 20), 1);
    expect(defaultDisplayWeek(DateTime(2026, 9, 13, 19, 59), start, 20), 1);
    expect(defaultDisplayWeek(DateTime(2026, 9, 13, 20, 0), start, 20), 2);
    expect(defaultDisplayWeek(DateTime(2026, 9, 14, 0, 0), start, 20), 2);
    expect(defaultDisplayWeek(DateTime(2026, 8, 1, 10, 0), start, 20), 1);
    expect(defaultDisplayWeek(DateTime(2027, 12, 31, 10, 0), start, 20), 20);
  });

  test('parseWeeks 支持区间、枚举、单双周', () {
    expect(parseWeeks([1, 2, 2, 3]), [1, 2, 3]);
    expect(parseWeeks('1-5'), [1, 2, 3, 4, 5]);
    expect(parseWeeks('1-8单'), [1, 3, 5, 7]);
    expect(parseWeeks('2-8双,10'), [2, 4, 6, 8, 10]);
  });

  test('正则 V-9.0 风格 JSON：课表/学期/考试/成绩解析并落盘持久化', () async {
    SharedPreferences.setMockInitialValues({});
    final sample = jsonEncode({
      'source': 'haut-zhengfang-v9',
      'semester': {
        'name': '2026-2027-1',
        'startMonday': '2026-09-07',
        'totalWeeks': 20,
      },
      'courses': [
        {
          'name': '高等数学',
          'weekday': '周一',
          'start': '08:00',
          'end': '09:40',
          'room': '教三-201',
          'weeks': '1-16',
          'teacher': '张老师',
          'credits': 4,
          'note': '必修',
        },
        {
          'name': '数据结构',
          'weekday': 3,
          'start': '14:00',
          'end': '15:40',
          'room': '计算机楼-402',
          'weeks': [1, 2, 3, 5, 7],
          'credits': 3.5,
        },
      ],
      'exams': [
        {
          'course': '高等数学',
          'date': '2027-01-10',
          'start': '09:00',
          'end': '11:00',
          'room': '教三-201',
          'seat': '12',
          'note': '闭卷',
        },
      ],
      'grades': [
        {'course': '高等数学', 'term': '2026-2027-1', 'credits': 4, 'score': 90, 'gpa': 3.7, 'category': '必修'},
        {'course': '数据结构', 'term': '2026-2027-1', 'credits': 3.5, 'score': 88, 'gpa': 3.5, 'category': '必修'},
      ],
    });

    final store = ScheduleStore(localDeviceId: 'pc');
    await store.load();
    final result = await store.importText(sample);
    expect(result.total, 2);
    expect(store.courses.first.name, '高等数学');
    expect(store.courses.first.weeks, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]);
    expect(store.courses.first.teacher, '张老师');
    expect(store.courses.first.credits, 4);
    expect(store.courses.first.inWeek(16), isTrue);
    expect(store.courses.first.inWeek(17), isFalse);
    expect(store.courses.last.inWeek(4), isFalse);
    expect(store.courses.last.inWeek(5), isTrue);
    expect(store.semester?.name, '2026-2027-1');
    expect(store.semester?.totalWeeks, 20);
    expect(store.exams.single.course, '高等数学');
    expect(store.exams.single.start, 9 * 60);
    expect(store.exams.single.seat, '12');
    expect(store.grades, hasLength(2));
    expect(store.grades.first.gpa, 3.7);

    final restarted = ScheduleStore(localDeviceId: 'pc');
    await restarted.load();
    expect(restarted.courses, hasLength(2));
    expect(restarted.courses.first.teacher, '张老师');
    expect(restarted.semester?.name, '2026-2027-1');
    expect(restarted.exams.single.room, '教三-201');
    expect(restarted.grades, hasLength(2));
    expect(restarted.contentDigest, store.contentDigest);
  });

  test('JSON 导入非法内容不破坏旧数据；双端同步携带考试与成绩', () async {
    SharedPreferences.setMockInitialValues({});
    final a = ScheduleStore(localDeviceId: 'pc');
    await a.load();
    await a.importText(jsonEncode({
      'courses': [
        {'name': '操作系统', 'weekday': 2, 'start': '10:00', 'end': '11:40', 'room': 'A101'},
      ],
    }));
    await expectLater(
        a.importText(jsonEncode({
          'courses': [
            {'name': '', 'weekday': 2, 'start': '10:00', 'end': '11:40'},
          ],
        })),
        throwsA(isA<ScheduleImportException>()));
    expect(a.courses.single.name, '操作系统');

    await a.importText(jsonEncode({
      'exams': [
        {'course': '操作系统', 'date': '2027-01-12', 'start': '14:00', 'end': '16:00', 'room': 'B202'},
      ],
      'grades': [
        {'course': '操作系统', 'credits': 4, 'score': 92, 'gpa': 3.9, 'term': '2026-2027-1'},
      ],
    }));
    expect(a.courses.single.name, '操作系统');
    expect(a.exams.single.course, '操作系统');
    expect(a.grades.single.score, 92);

    // 另一台设备是独立的本机存储：清空共享的模拟 Prefs 后再加载。
    SharedPreferences.setMockInitialValues({});
    final b = ScheduleStore(localDeviceId: 'phone');
    await b.load();
    final merged = await b.merge('pc', a.payload());
    expect(merged, isTrue);
    expect(b.courses.single.name, '操作系统');
    expect(b.exams.single.room, 'B202');
    expect(b.grades.single.gpa, 3.9);
  });
}
