import 'dart:convert';

import '../models/schedule_models.dart';

/// 一次导入携带的课表 / 学期 / 考试 / 成绩。
class ScheduleImportBundle {
  const ScheduleImportBundle({
    required this.courses,
    this.semester,
    this.practices = const [],
    this.exams,
    this.grades,
  });

  final List<ScheduleCourse> courses;
  final List<String> practices;
  final SemesterMeta? semester;
  final List<ExamItem>? exams;
  final List<GradeItem>? grades;
}

/// 解析 JSON 导入文件：通用格式，也兼容正方 V-9.0 导出的结构。
/// 根节点可为对象（含 courses / semester / exams / grades）或直接的课程数组。
ScheduleImportBundle parseScheduleJson(String text) {
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    throw const ScheduleImportException('不是合法的 JSON 文件');
  }
  if (decoded is List) {
    if (decoded.isEmpty) throw const ScheduleImportException("没有有效课程");
    return ScheduleImportBundle(
      courses: _parseCourses(decoded),
    );
  }
  if (decoded is! Map) {
    throw const ScheduleImportException('JSON 顶层必须是对象或课程数组');
  }
  final root = Map<String, dynamic>.from(decoded);
  final rawCourses = root['courses'];
  final courses = _parseCourses(rawCourses is List ? rawCourses : const []);
  SemesterMeta? semester;
  if (root['semester'] is Map) {
    semester = SemesterMeta.fromJson(root['semester']);
    if (semester == null) {
      throw const ScheduleImportException(
          'semester 需要 name 与 startMonday（YYYY-MM-DD）');
    }
  }
  List<ExamItem>? exams;
  if (root['exams'] is List) {
    exams = [
      for (final raw in root['exams'] as List)
        if (ExamItem.fromJson(raw) case final exam?) exam,
    ];
  }
  List<GradeItem>? grades;
  if (root['grades'] is List) {
    grades = [
      for (final raw in root['grades'] as List)
        if (GradeItem.fromJson(raw) case final grade?) grade,
    ];
  }
  if (courses.isEmpty &&
      (exams?.isEmpty ?? true) &&
      (grades?.isEmpty ?? true)) {
    throw const ScheduleImportException('JSON 里没有可导入的课表、考试或成绩');
  }
  return ScheduleImportBundle(
    courses: courses,
    practices: [
      if (root['practices'] is List)
        for (final note in root['practices'] as List)
          if (note is String && note.trim().isNotEmpty) note.trim()
    ],
    semester: semester,
    exams: exams,
    grades: grades,
  );
}

List<ScheduleCourse> _parseCourses(List<dynamic> rawList) {
  final byId = <String, ScheduleCourse>{};
  var index = 0;
  for (final raw in rawList) {
    index++;
    if (raw is! Map) {
      throw ScheduleImportException('courses 第 $index 项不是对象');
    }
    final name = '${raw['name'] ?? ''}'.trim();
    if (name.isEmpty) {
      throw ScheduleImportException('courses 第 $index 项缺少课程名 name');
    }
    final weekday = _parseWeekday(raw['weekday'] ?? raw['week']);
    if (weekday == null) {
      throw ScheduleImportException('courses 第 $index 项「$name」的 weekday 无法识别');
    }
    final start = _parseClockValue(raw['start'] ?? raw['startTime']);
    final end = _parseClockValue(raw['end'] ?? raw['endTime']);
    if (start == null || end == null || start >= end) {
      throw ScheduleImportException(
          'courses 第 $index 项「$name」的时间无效（start/end 用 HH:MM）');
    }
    final rawWeeks = raw['weeks'] ?? raw['zcd'] ?? raw['周次'];
    final parsedWeeks = parseWeeks(rawWeeks);
    if (parsedWeeks.isEmpty &&
        rawWeeks != null &&
        !(rawWeeks is List && rawWeeks.isEmpty) &&
        !['', '全周', '每周', '全部'].contains(rawWeeks.toString().trim())) {
      throw ScheduleImportException('课程 $name 的周次无法识别');
    }
    final course = ScheduleCourse(
      name: name,
      weekday: weekday,
      start: start,
      end: end,
      room: sanitizeRoom('${raw['room'] ?? raw['location'] ?? ''}'),
      weeks: parsedWeeks,
      teacher: sanitizeTeacher('${raw['teacher'] ?? ''}'),
      credits: _parseNumber(raw['credits']),
      note: '${raw['note'] ?? ''}'.trim(),
    );
    final previous = byId[course.id];
    if (previous == null) {
      byId[course.id] = course;
    } else {
      final weeks = previous.weeks.isEmpty || course.weeks.isEmpty
          ? <int>[]
          : ({...previous.weeks, ...course.weeks}.toList()..sort());
      byId[course.id] =
          ScheduleCourse.fromJson({...course.toJson(), 'weeks': weeks})!;
    }
  }
  return byId.values.toList()..sort(ScheduleParser.compareCourses);
}

int? _parseWeekday(Object? raw) {
  if (raw is int) return raw >= 1 && raw <= 7 ? raw : null;
  if (raw is String) return ScheduleParser.parseWeekday(raw);
  return null;
}

int? _parseClockValue(Object? raw) {
  if (raw is int) return raw >= 0 && raw < 24 * 60 ? raw : null;
  if (raw is String) return ScheduleParser.parseClock(raw);
  return null;
}

double _parseNumber(Object? raw) {
  if (raw is num) return raw.toDouble();
  if (raw is String) return double.tryParse(raw.trim()) ?? 0;
  return 0;
}

/// 周次解析：支持 [1,2,3]、"1-16"、"1-16单"、"1,3,5-7"。
List<int> parseWeeks(Object? raw) {
  if (raw is int && raw > 0 && raw <= 60) return [raw];
  if (raw == null) return const [];
  if (raw is List) {
    return {
      for (final item in raw)
        if (item is String || item is int) ...parseWeeks(item),
    }.toList()
      ..sort();
  }
  if (raw is! String) return const [];
  final out = <int>{};
  // 去掉「第X周」「周」等修饰，只留下数字与分隔符，兼容 PDF/教务原文。
  final cleaned = raw
      .replaceAll(RegExp(r'(?:第)?\d+\s*(?:[-~—至]\s*\d+)?\s*节'), '')
      .replaceAll(RegExp(r'周次\s*[:：]?'), '')
      .replaceAll(RegExp(r'\s*[-~—–至]\s*'), '-')
      .replaceAll(RegExp(r'\s+(?=[（(][单双])'), '')
      .replaceAll(RegExp(r'[（(]\s*单\s*[）)]'), '单')
      .replaceAll(RegExp(r'[（(]\s*双\s*[）)]'), '双')
      .replaceAll(RegExp(r'第'), '')
      .replaceAll(RegExp(r'[（(][^）)]*[）)]'), '')
      .replaceAll(RegExp(r'周'), '')
      .replaceAll(RegExp(r'[–—~至]'), '-');
  for (final part in cleaned.split(RegExp(r'[,，、;；\s]+'))) {
    if (part.isEmpty) continue;
    final odd = part.endsWith('单');
    final even = part.endsWith('双');
    final core = odd || even ? part.substring(0, part.length - 1) : part;
    final match = RegExp(r'^(\d+)(?:-(\d+))?$').firstMatch(core);
    if (match == null) continue;
    final from = int.parse(match.group(1)!);
    final to = match.group(2) != null ? int.parse(match.group(2)!) : from;
    if (from <= 0 || to < from || to > 60) continue;
    for (var w = from; w <= to; w++) {
      if (odd && w.isEven) continue;
      if (even && w.isOdd) continue;
      out.add(w);
    }
  }
  return out.toList()..sort();
}

/// 极简 ICS 日历解析：VEVENT 的 SUMMARY→课程名，DTSTART/DTEND→星期与时间，
/// LOCATION→教室；RRULE 的 COUNT 次数按第 1..n 周记（无 RRULE 则视为全部周次）。
List<ScheduleCourse> parseIcsCourses(String text) {
  final unfolded = text.replaceAll(RegExp(r'\r?\n[ \t]'), '');
  final byId = <String, ScheduleCourse>{};
  final events =
      RegExp(r'BEGIN:VEVENT(.*?)END:VEVENT', dotAll: true, caseSensitive: false)
          .allMatches(unfolded);
  String? field(String body, String name) {
    final match =
        RegExp('^$name(?:[^:]*):(.+)\$', multiLine: true, caseSensitive: false)
            .firstMatch(body);
    return match?.group(1)?.trim();
  }

  ({int hour, int minute})? clockOf(String raw) {
    final match = RegExp(r'T(\d{2})(\d{2})').firstMatch(raw);
    if (match == null) return null;
    final hour = int.parse(match.group(1)!);
    final minute = int.parse(match.group(2)!);
    if (hour > 23 || minute > 59) return null;
    return (hour: hour, minute: minute);
  }

  int? weeksOf(String? rrule) {
    if (rrule == null) return null;
    final count = RegExp(r'COUNT=(\d+)').firstMatch(rrule);
    if (count == null) return null;
    final n = int.parse(count.group(1)!).clamp(1, 60);
    return n;
  }

  for (final event in events) {
    final body = event.group(1) ?? '';
    final summary = field(body, 'SUMMARY');
    final dtstart = field(body, 'DTSTART');
    if (summary == null || summary.isEmpty || dtstart == null) continue;
    final dateMatch = RegExp(r'(\d{4})(\d{2})(\d{2})').firstMatch(dtstart);
    final startClock = clockOf(dtstart);
    if (dateMatch == null || startClock == null) continue;
    final date = DateTime(int.parse(dateMatch.group(1)!),
        int.parse(dateMatch.group(2)!), int.parse(dateMatch.group(3)!));
    final start = startClock.hour * 60 + startClock.minute;
    var end = start + 100;
    final dtend = field(body, 'DTEND');
    final endClock = dtend == null ? null : clockOf(dtend);
    if (endClock != null) {
      final candidate = endClock.hour * 60 + endClock.minute;
      if (candidate > start) end = candidate;
    }
    final count = weeksOf(field(body, 'RRULE'));
    final course = ScheduleCourse(
      name: summary,
      weekday: date.weekday,
      start: start,
      end: end,
      room: field(body, 'LOCATION') ?? '',
      weeks: count == null ? const [] : [for (var w = 1; w <= count; w++) w],
      note: 'ICS 导入',
    );
    final previous = byId[course.id];
    if (previous == null) {
      byId[course.id] = course;
    } else {
      final weeks = previous.weeks.isEmpty || course.weeks.isEmpty
          ? <int>[]
          : ({...previous.weeks, ...course.weeks}.toList()..sort());
      byId[course.id] =
          ScheduleCourse.fromJson({...course.toJson(), 'weeks': weeks})!;
    }
  }
  return byId.values.toList()..sort(ScheduleParser.compareCourses);
}
