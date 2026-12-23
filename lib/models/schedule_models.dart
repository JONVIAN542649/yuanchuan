import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../services/edu_import.dart' show parseWeeks;

/// 周次解析的薄封装：CSV 解析器用，避免模型层直接依赖导入模块的实现细节。
List<int> parseWeekList(String raw) => parseWeeks(raw);

/// 课表插件的数据模型与导入解析。
///
/// 设计取舍：
/// - 一门课用「课程名 + 星期 + 开始 + 结束 + 教室」派生稳定 id，
///   两端各自导入同一份文件会得到同一批 id，合并时天然对齐，不产生重复。
/// - 时间是「当天 0 点起的分钟数」，排序、比较、跨端序列化都不带时区歧义。
/// - 解析失败抛 [ScheduleImportException]，调用方据此保留旧课表（绝不半覆盖）。

const List<String> weekdayNames = [
  '周一',
  '周二',
  '周三',
  '周四',
  '周五',
  '周六',
  '周日',
];

/// 分钟数 → `HH:MM`。
String formatMinutes(int minutes) {
  final clamped = minutes.clamp(0, 24 * 60 - 1);
  final hour = clamped ~/ 60;
  final minute = clamped % 60;
  return '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
}

/// 稳定 id：内容哈希前 16 位，够短也不会撞。
String scheduleCourseId(
    String name, int weekday, int start, int end, String room,
    [String teacher = ""]) {
  final key =
      '${name.trim()}|$weekday|$start|$end|${room.trim()}${teacher.trim().isEmpty ? '' : '|${teacher.trim()}'}';
  final digest = sha256.convert(utf8.encode(key)).toString();
  return digest.substring(0, 16);
}

final _nonTeacherPattern = RegExp(
  r'^(?:考试|考查|必修|选修|任选|公选|限选|通识|核心|理论|实验|实践|讲课|上机|未排|无|待定|正常|停课|调课|补课|线上|线下|闭卷|开卷|机考|笔试|论文|报告|考核|考察|重修|免修|双语|全英文|[\-—–_\s]+)$',
);
final _nonTeacherContainsPattern = RegExp(
  r'(?:校区|教学楼|实验楼|实训楼|体育馆|操场|学分|课时|学时|教学班)',
);

/// 清洗课程教师字段：清除「考试/考查/必修/—」等非教师占位或元信息。
String sanitizeTeacher(String raw) {
  final cleaned = raw.trim();
  if (cleaned.isEmpty) return '';
  if (_nonTeacherPattern.hasMatch(cleaned)) return '';
  if (_nonTeacherContainsPattern.hasMatch(cleaned)) return '';
  return cleaned;
}

/// 清洗教室字段：清除纯横线或「无/待定/未排」等无效占位。
String sanitizeRoom(String raw) {
  final cleaned = raw.trim();
  if (cleaned.isEmpty) return '';
  if (RegExp(r'^(?:[\-—–_\s]+|无|待定|未排)$').hasMatch(cleaned)) return '';
  return cleaned;
}

class ScheduleCourse {
  ScheduleCourse({
    required this.name,
    required this.weekday,
    required this.start,
    required this.end,
    required String room,
    List<int> weeks = const [],
    String teacher = '',
    this.credits = 0,
    this.note = '',
  })  : assert(weekday >= 1 && weekday <= 7),
        room = sanitizeRoom(room),
        teacher = sanitizeTeacher(teacher),
        weeks = List.unmodifiable(
            (weeks.where((w) => w > 0).toSet().toList()..sort())),
        id = scheduleCourseId(
            name, weekday, start, end, sanitizeRoom(room), sanitizeTeacher(teacher));

  final String id;

  /// 课程名。
  final String name;

  /// 1 = 周一 … 7 = 周日。
  final int weekday;

  /// 当天 0 点起的分钟数。
  final int start;
  final int end;

  /// 教室 / 上课地点；空字符串表示未填。
  final String room;

  /// 上课周次（如 [1,2,3,5]）；空列表 = 全部周次。
  final List<int> weeks;

  /// 任课教师。
  final String teacher;

  /// 学分。
  final double credits;

  /// 备注（如单双周说明、课程类别）。
  final String note;

  bool inWeek(int week) => weeks.isEmpty || weeks.contains(week);

  String get weekdayLabel => weekdayNames[weekday - 1];
  String get timeLabel => '${formatMinutes(start)}–${formatMinutes(end)}';

  Map<String, dynamic> toJson() => {
        'name': name,
        'weekday': weekday,
        'start': start,
        'end': end,
        'room': room,
        if (weeks.isNotEmpty) 'weeks': weeks,
        if (teacher.isNotEmpty) 'teacher': teacher,
        if (credits != 0) 'credits': credits,
        if (note.isNotEmpty) 'note': note,
      };

  static ScheduleCourse? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    final weekday = raw['weekday'];
    final start = raw['start'];
    final end = raw['end'];
    final room = raw['room'];
    if (name is! String || name.trim().isEmpty) return null;
    if (weekday is! int || weekday < 1 || weekday > 7) return null;
    if (start is! int || end is! int) return null;
    if (start < 0 || end > 24 * 60 || start >= end) return null;
    final weeks = <int>[
      if (raw['weeks'] is List)
        for (final w in raw['weeks'] as List)
          if (w is int && w > 0) w,
    ];
    return ScheduleCourse(
      name: name.trim(),
      weekday: weekday,
      start: start,
      end: end,
      room: room is String ? room.trim() : '',
      weeks: weeks,
      teacher:
          raw['teacher'] is String ? (raw['teacher'] as String).trim() : '',
      credits: raw['credits'] is num ? (raw['credits'] as num).toDouble() : 0,
      note: raw['note'] is String ? (raw['note'] as String).trim() : '',
    );
  }

  @override
  String toString() => '$name $weekdayLabel $timeLabel $room';
}

/// 导入失败：消息直接展示给用户，说明是哪一行、错在哪。
class ScheduleImportException implements Exception {
  const ScheduleImportException(this.message);

  final String message;

  @override
  String toString() => message;
}

class ScheduleImportResult {
  const ScheduleImportResult({
    required this.total,
    required this.added,
    required this.removed,
    required this.unchanged,
  });

  final int total;
  final int added;
  final int removed;
  final int unchanged;

  String get summary => total == 0
      ? '课表已清空'
      : '导入 $total 门课（新增 $added、移除 $removed、未变 $unchanged）';
}

/// 学期信息：第几学期、第 1 周周一日期与总周数。
class SemesterMeta {
  const SemesterMeta({
    required this.name,
    required this.startMonday,
    this.totalWeeks = 20,
  });

  final String name;
  final DateTime startMonday;
  final int totalWeeks;

  Map<String, dynamic> toJson() => {
        'name': name,
        'startMonday': startMonday.toIso8601String(),
        'totalWeeks': totalWeeks,
      };

  static SemesterMeta? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    final start = raw['startMonday'] is String
        ? DateTime.tryParse(raw['startMonday'] as String)
        : null;
    if (name is! String || name.trim().isEmpty || start == null) return null;
    final total = raw['totalWeeks'];
    return SemesterMeta(
      name: name.trim(),
      startMonday: DateTime(start.year, start.month, start.day),
      totalWeeks: total is int && total > 0 ? total : 20,
    );
  }
}

/// 考试安排条目。
class ExamItem {
  const ExamItem({
    required this.course,
    required this.date,
    this.start = 9 * 60,
    this.end = 11 * 60,
    this.room = '',
    this.seat = '',
    this.note = '',
  });

  final String course;
  final DateTime date;
  final int start;
  final int end;
  final String room;
  final String seat;
  final String note;

  String get dateLabel =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  String get timeLabel => '${formatMinutes(start)}–${formatMinutes(end)}';

  Map<String, dynamic> toJson() => {
        'course': course,
        'date': date.toIso8601String(),
        'start': start,
        'end': end,
        'room': room,
        'seat': seat,
        'note': note,
      };

  static ExamItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final course = raw['course'];
    final dateRaw = raw['date'];
    if (course is! String || course.trim().isEmpty) return null;
    final date = dateRaw is String ? DateTime.tryParse(dateRaw) : null;
    if (date == null) return null;
    int minutes(Object? value, int fallback) {
      if (value is int) return value.clamp(0, 24 * 60 - 1);
      if (value is String) {
        final parsed = ScheduleParser.parseClock(value);
        if (parsed != null) return parsed;
      }
      return fallback;
    }

    final start = minutes(raw['start'], 9 * 60);
    final end = minutes(raw['end'], 11 * 60);
    return ExamItem(
      course: course.trim(),
      date: DateTime(date.year, date.month, date.day),
      start: start,
      end: end > start ? end : start + 60,
      room: raw['room'] is String ? (raw['room'] as String).trim() : '',
      seat: raw['seat'] is String ? (raw['seat'] as String).trim() : '',
      note: raw['note'] is String ? (raw['note'] as String).trim() : '',
    );
  }
}

/// 成绩条目。
class GradeItem {
  const GradeItem({
    required this.course,
    this.term = '',
    this.credits = 0,
    this.score = 0,
    this.gpa = 0,
    this.category = '',
  });

  final String course;
  final String term;
  final double credits;
  final double score;
  final double gpa;
  final String category;

  Map<String, dynamic> toJson() => {
        'course': course,
        'term': term,
        'credits': credits,
        'score': score,
        'gpa': gpa,
        'category': category,
      };

  static GradeItem? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final course = raw['course'];
    if (course is! String || course.trim().isEmpty) return null;
    double number(Object? value) {
      if (value is num) return value.toDouble();
      if (value is String) return double.tryParse(value.trim()) ?? 0;
      return 0;
    }

    return GradeItem(
      course: course.trim(),
      term: raw['term'] is String ? (raw['term'] as String).trim() : '',
      credits: number(raw['credits']),
      score: number(raw['score']),
      gpa: number(raw['gpa']),
      category:
          raw['category'] is String ? (raw['category'] as String).trim() : '',
    );
  }
}

/// 按日期计算的「本周」教学周：第 1 周从 [startMonday] 起算，不做周日 20:00 预览偏移，
/// 结果钳位在 1..totalWeeks。
int currentTeachingWeek(DateTime now, DateTime startMonday, int totalWeeks) {
  final total = totalWeeks < 1 ? 1 : totalWeeks;
  final startUtc =
      DateTime.utc(startMonday.year, startMonday.month, startMonday.day);
  final todayUtc = DateTime.utc(now.year, now.month, now.day);
  final days = todayUtc.difference(startUtc).inDays;
  final week = days < 0 ? 1 : days ~/ 7 + 1;
  return week.clamp(1, total);
}

/// 默认展示的教学周：第 1 周从 [startMonday] 起算，周日 20:00 及以后自动预览下一周，
/// 结果钳位在 1..totalWeeks。
int defaultDisplayWeek(DateTime now, DateTime startMonday, int totalWeeks) {
  final total = totalWeeks < 1 ? 1 : totalWeeks;
  var week = currentTeachingWeek(now, startMonday, total);
  if (now.weekday == DateTime.sunday && now.hour >= 20) week += 1;
  return week.clamp(1, total);
}

/// 当本地或导入数据缺少学期元数据但课程携带周次时，按当前日期推算学期起始周一。
/// 秋季（8-12 月及 1 月）取 9 月 1 日所在周的周一；春季（2-7 月）取 3 月 1 日所在周的周一。
SemesterMeta inferFallbackSemester(DateTime now, List<ScheduleCourse> courses) {
  var maxWeek = 20;
  for (final c in courses) {
    for (final w in c.weeks) {
      if (w > maxWeek) maxWeek = w;
    }
  }
  final DateTime anchor;
  if (now.month >= 8 || now.month == 1) {
    final fallYear = now.month == 1 ? now.year - 1 : now.year;
    anchor = DateTime(fallYear, 9, 1);
  } else {
    anchor = DateTime(now.year, 3, 1);
  }
  final startMonday =
      anchor.subtract(Duration(days: anchor.weekday - DateTime.monday));
  return SemesterMeta(
    name: '当前学期',
    startMonday: DateTime(startMonday.year, startMonday.month, startMonday.day),
    totalWeeks: maxWeek,
  );
}

/// 课表导入解析：CSV / TSV / 分号分隔，带表头。
///
/// 支持的表头别名（大小写与空格无关）：
/// - 课程名：课程 / 课程名 / 课程名称 / 名称 / course / name
/// - 星期：星期 / 周几 / 星期几 / 周 / weekday / day
/// - 开始：开始 / 开始时间 / 上课时间 / start
/// - 结束：结束 / 结束时间 / 下课时间 / end
/// - 时间：时间 / 上课时段 / time（写成 `08:00-09:40` 时用这一列代替开始/结束）
/// - 教室：教室 / 地点 / 上课地点 / room / location
///
/// 没有表头时按「课程名, 星期, 开始, 结束, 教室」顺序读。
class ScheduleParser {
  static const _nameAliases = {
    '课程',
    '课程名',
    '课程名称',
    '名称',
    'course',
    'coursename',
    'name',
  };
  static const _weekdayAliases = {
    '星期',
    '周几',
    '星期几',
    '周',
    'weekday',
    'day',
    'week',
  };
  static const _startAliases = {
    '开始',
    '开始时间',
    '上课时间',
    'start',
    'starttime',
    'from',
  };
  static const _endAliases = {
    '结束',
    '结束时间',
    '下课时间',
    'end',
    'endtime',
    'to',
  };
  static const _timeAliases = {
    '时间',
    '上课时段',
    '时段',
    'time',
    'period',
  };
  static const _roomAliases = {
    '教室',
    '地点',
    '上课地点',
    '位置',
    'room',
    'location',
    'classroom',
  };
  static const _weeksAliases = {
    '周次',
    '周数',
    '起止周',
    '上课周次',
    '周',
    'weeks',
    'week',
  };
  static const _teacherAliases = {
    '教师',
    '老师',
    '任课教师',
    '授课教师',
    'teacher',
  };
  static const _creditsAliases = {
    '学分',
    'credits',
    'credit',
  };

  static String _normalize(String value) => value
      .trim()
      .toLowerCase()
      .replaceAll(' ', '')
      .replaceAll('　', '')
      .replaceAll('_', '');

  /// 解析整份文本；任何一行不合法就整份失败（不返回半份结果）。
  static List<ScheduleCourse> parse(String text) {
    final cleaned = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = [
      for (final line in cleaned.split('\n'))
        if (line.trim().isNotEmpty) line,
    ];
    if (lines.isEmpty) {
      throw const ScheduleImportException('文件是空的，没有可导入的内容');
    }
    final delimiter = _detectDelimiter(lines.first);
    final header = _split(lines.first, delimiter);
    final columns = _mapHeader(header);
    final hasHeader = columns != null;
    final dataLines = hasHeader ? lines.skip(1) : lines;
    final layout = columns ??
        const _Columns(
          name: 0,
          weekday: 1,
          start: 2,
          end: 3,
          room: 4,
          time: null,
        );
    final courses = <String, ScheduleCourse>{};
    var lineNumber = hasHeader ? 1 : 0;
    for (final line in dataLines) {
      lineNumber++;
      if (line.trim().isEmpty) continue;
      final cells = _split(line, delimiter);
      if (cells.every((cell) => cell.trim().isEmpty)) continue;
      final course = _parseRow(cells, layout, lineNumber);
      // 同一份文件里重复的行只留一份。
      courses[course.id] = course;
    }
    if (courses.isEmpty) {
      throw const ScheduleImportException('没有解析出任何课程，请检查文件内容');
    }
    return courses.values.toList()..sort(compareCourses);
  }

  static int compareCourses(ScheduleCourse a, ScheduleCourse b) {
    if (a.weekday != b.weekday) return a.weekday.compareTo(b.weekday);
    if (a.start != b.start) return a.start.compareTo(b.start);
    final byName = a.name.compareTo(b.name);
    return byName != 0 ? byName : a.room.compareTo(b.room);
  }

  static String _detectDelimiter(String headerLine) {
    if (headerLine.contains('\t')) return '\t';
    if (headerLine.contains(';') && !headerLine.contains(',')) return ';';
    return ',';
  }

  /// 最小 CSV 切分：支持双引号包裹与 `""` 转义。
  static List<String> _split(String line, String delimiter) {
    final cells = <String>[];
    final buffer = StringBuffer();
    var quoted = false;
    for (var i = 0; i < line.length; i++) {
      final char = line[i];
      if (quoted) {
        if (char == '"') {
          if (i + 1 < line.length && line[i + 1] == '"') {
            buffer.write('"');
            i++;
          } else {
            quoted = false;
          }
        } else {
          buffer.write(char);
        }
        continue;
      }
      if (char == '"') {
        quoted = true;
      } else if (char == delimiter) {
        cells.add(buffer.toString());
        buffer.clear();
      } else {
        buffer.write(char);
      }
    }
    cells.add(buffer.toString());
    return cells;
  }

  static _Columns? _mapHeader(List<String> header) {
    int? name;
    int? weekday;
    int? start;
    int? end;
    int? time;
    int? room;
    int? weeks;
    int? teacher;
    int? credits;
    for (var i = 0; i < header.length; i++) {
      final key = _normalize(header[i]);
      if (key.isEmpty) continue;
      if (_nameAliases.contains(key)) {
        name ??= i;
      } else if (_weekdayAliases.contains(key)) {
        weekday ??= i;
      } else if (_startAliases.contains(key)) {
        start ??= i;
      } else if (_endAliases.contains(key)) {
        end ??= i;
      } else if (_timeAliases.contains(key)) {
        time ??= i;
      } else if (_roomAliases.contains(key)) {
        room ??= i;
      } else if (_weeksAliases.contains(key)) {
        weeks ??= i;
      } else if (_teacherAliases.contains(key)) {
        teacher ??= i;
      } else if (_creditsAliases.contains(key)) {
        credits ??= i;
      }
    }
    if (name == null || weekday == null) return null;
    if (start == null && time == null) return null;
    return _Columns(
      name: name,
      weekday: weekday,
      start: start,
      end: end,
      time: time,
      room: room,
      weeks: weeks,
      teacher: teacher,
      credits: credits,
    );
  }

  static ScheduleCourse _parseRow(
    List<String> cells,
    _Columns layout,
    int lineNumber,
  ) {
    String cell(int? index) {
      if (index == null || index < 0 || index >= cells.length) return '';
      return cells[index].trim();
    }

    final name = cell(layout.name);
    if (name.isEmpty) {
      throw ScheduleImportException('第 $lineNumber 行：课程名为空');
    }
    final weekday = parseWeekday(cell(layout.weekday));
    if (weekday == null) {
      throw ScheduleImportException(
          '第 $lineNumber 行：星期「${cell(layout.weekday)}」无法识别（写 周一…周日 或 1…7）');
    }
    var start = layout.start == null ? null : parseClock(cell(layout.start));
    var end = layout.end == null ? null : parseClock(cell(layout.end));
    if (start == null || end == null) {
      final range = parseTimeRange(cell(layout.time));
      start ??= range?.$1;
      end ??= range?.$2;
    }
    if (start == null || end == null) {
      final raw =
          '${cell(layout.start)} ${cell(layout.end)} ${cell(layout.time)}'
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim();
      throw ScheduleImportException(
          '第 $lineNumber 行：时间「$raw」无法识别（写 08:00 或 08:00-09:40）');
    }
    if (start >= end) {
      throw ScheduleImportException(
          '第 $lineNumber 行：开始时间 ${formatMinutes(start)} 不早于结束时间 ${formatMinutes(end)}');
    }
    final weeks = layout.weeks == null
        ? const <int>[]
        : parseWeekList(cell(layout.weeks));
    final creditsText = cell(layout.credits);
    return ScheduleCourse(
      name: name,
      weekday: weekday,
      start: start,
      end: end,
      room: cell(layout.room),
      weeks: weeks,
      teacher: cell(layout.teacher),
      credits: double.tryParse(creditsText) ?? 0,
    );
  }

  /// `周一` / `星期一` / `礼拜一` / `1` / `一` / `Mon` → 1…7。
  static int? parseWeekday(String raw) {
    final value = _normalize(raw);
    if (value.isEmpty) return null;
    const digits = {
      '1': 1,
      '2': 2,
      '3': 3,
      '4': 4,
      '5': 5,
      '6': 6,
      '7': 7,
      '一': 1,
      '二': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '日': 7,
      '天': 7,
    };
    final direct = digits[value];
    if (direct != null) return direct;
    for (final prefix in const ['星期', '礼拜', '周']) {
      if (value.startsWith(prefix)) {
        return digits[value.substring(prefix.length)];
      }
    }
    const english = {
      'mon': 1,
      'monday': 1,
      'tue': 2,
      'tues': 2,
      'tuesday': 2,
      'wed': 3,
      'wednesday': 3,
      'thu': 4,
      'thur': 4,
      'thurs': 4,
      'thursday': 4,
      'fri': 5,
      'friday': 5,
      'sat': 6,
      'saturday': 6,
      'sun': 7,
      'sunday': 7,
    };
    return english[value];
  }

  /// `8:00` / `08:00` / `8:00:00` / `8点` / `8点30分` / `8` → 分钟数。
  static int? parseClock(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return null;
    int hour;
    int minute;
    final colon =
        RegExp(r'^(\d{1,2})[:：](\d{1,2})(?:[:：](\d{1,2}))?$').firstMatch(value);
    if (colon != null) {
      hour = int.parse(colon.group(1)!);
      minute = int.parse(colon.group(2)!);
      final second = colon.group(3) == null ? 0 : int.parse(colon.group(3)!);
      if (second > 59) return null;
    } else {
      final chinese =
          RegExp(r'^(\d{1,2})(?:[点时](?:(\d{1,2})分?)?)?$').firstMatch(value);
      if (chinese == null) return null;
      hour = int.parse(chinese.group(1)!);
      minute = chinese.group(2) == null ? 0 : int.parse(chinese.group(2)!);
    }
    if (hour > 23 || minute > 59) return null;
    return hour * 60 + minute;
  }

  /// `08:00-09:40` / `08:00~09:40` / `08:00 09:40` → (开始, 结束)。
  static (int, int)? parseTimeRange(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return null;
    final parts = value.split(RegExp(r'\s*(?:-|–|—|~|～|至|到)\s*'));
    if (parts.length < 2) return null;
    final start = parseClock(parts[0]);
    final end = parseClock(parts[1]);
    if (start == null || end == null) return null;
    return (start, end);
  }
}

class _Columns {
  const _Columns({
    required this.name,
    required this.weekday,
    this.start,
    this.end,
    this.time,
    this.room,
    this.weeks,
    this.teacher,
    this.credits,
  });

  final int name;
  final int weekday;
  final int? start;
  final int? end;
  final int? time;
  final int? room;
  final int? weeks;
  final int? teacher;
  final int? credits;
}

/// 课表导入模板：用户点「下载模板」/ 文档里贴的就是这份。
const String scheduleTemplateCsv = '''课程名,星期,开始时间,结束时间,教室
高等数学,周一,08:00,09:40,教三-201
大学英语,周一,10:00,11:40,外语楼-105
数据结构,周三,14:00,15:40,计算机楼-402
''';

String courseLabel(String name) => name
    .replaceAll(
        RegExp(
            r'【调[^】]*】|\[调[^\]]*\]|[★☆○●◇◆]|[（(]?(?:第)?\d+(?:\s*[-–—~至]\s*\d+)?(?:周|节)(?:[（(][单双][）)])?[）)]?'),
        '')
    .replaceAll(RegExp(r'\s+'), '')
    .trim();
String roomLabel(String room) {
  final cleaned = sanitizeRoom(room);
  if (cleaned.isEmpty) return '';
  final stripped = cleaned
      .replaceFirst(RegExp(r'^.*?校区\s*'), '')
      .replaceAll(RegExp(r'号(?:实训楼|教学楼)'), '-')
      .trim();
  return stripped.isEmpty ? cleaned : stripped;
}
List<String> practicesForWeek(List<String> notes, int? week) {
  final out = <String>[];
  for (final note in notes) {
    final match = RegExp(
            r'(?:第)?\d{1,2}(?:\s*[-~–—至]\s*\d{1,2})?周(?:[（(][单双][）)])?(?:[,，、]\d+(?:-\d+)?周(?:[（(][单双][）)])?)*')
        .firstMatch(note);
    if (match != null &&
        (week == null || !parseWeeks(match[0]!).contains(week))) {
      continue;
    }
    out.add(note.split(' / ').first);
  }
  return out;
}

/// Merge only within a day and the selected week's timetable. Never change stored IDs.
List<ScheduleCourse> coursesForWeek(
    List<ScheduleCourse> all, int week, List<(int, int)> periods) {
  final result = <ScheduleCourse>[];
  final sorted = all.where((c) => c.inWeek(week)).toList()
    ..sort(ScheduleParser.compareCourses);
  for (final c in sorted) {
    final i = result.lastIndexWhere((a) =>
        a.weekday == c.weekday &&
        courseLabel(a.name) == courseLabel(c.name) &&
        a.room == c.room &&
        a.teacher == c.teacher &&
        (a.end >= c.start ||
            [
              for (int k = 1; k < periods.length; k++)
                if (periods[k - 1].$2 == a.end && periods[k].$1 == c.start) k
            ].isNotEmpty));
    if (i < 0) {
      result.add(c);
      continue;
    }
    final a = result[i];
    result[i] = ScheduleCourse(
        name: a.name,
        weekday: c.weekday,
        start: a.start,
        end: a.end > c.end ? a.end : c.end,
        room: c.room,
        teacher: c.teacher,
        credits: c.credits,
        weeks: a.weeks.isEmpty
            ? c.weeks
            : c.weeks.isEmpty
                ? a.weeks
                : a.weeks.where(c.weeks.contains).toList(),
        note: {a.note, c.note, if (a.name != c.name) c.name}
            .where((s) => s.isNotEmpty)
            .join('\n'));
  }
  return result;
}
