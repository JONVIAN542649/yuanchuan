import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/schedule_models.dart';
import 'edu_import.dart';

/// 课表插件：本地存储 + 双端同步。
///
/// 版本（revision）是「微秒时间戳:设备 id」，整体替换而非逐条合并——
/// 课表是一次导入覆盖一次导入的数据，逐条合并只会产生「导入半份旧课表」
/// 这种没人能解释的结果。两端各改过一次时，revision 大的那份胜出，
/// 并把胜出方写进 [lastMergeNote] 让界面能说清「以谁的为准」。
class ScheduleStore extends ChangeNotifier {
  ScheduleStore({required this.localDeviceId});

  /// 本机设备 id，拼进 revision 里区分两端。
  final String localDeviceId;

  static const int currentSchemaVersion = 2;
  static const _schemaVersionKey = 'local_file_drop.schedule.schema_version';
  static const _coursesKey = 'local_file_drop.schedule.courses';
  static const _revisionKey = 'local_file_drop.schedule.revision';
  static const _syncedKey = 'local_file_drop.schedule.synced';
  static const _clearedKey = 'local_file_drop.schedule.cleared';
  static const _semesterKey = 'local_file_drop.schedule.semester';
  static const _inferredStartMondayKey =
      'local_file_drop.schedule.inferred_start_monday';
  static const _examsKey = 'local_file_drop.schedule.exams';
  static const _gradesKey = 'local_file_drop.schedule.grades';

  /// 导入文件的大小上限：2 MiB，覆盖 CSV / HTML / .xlsx 课表。
  static const maxImportBytes = 2 * 1024 * 1024;

  List<ScheduleCourse> _courses = const [];
  SemesterMeta? _semester;
  DateTime? _inferredStartMonday;
  List<ExamItem> _exams = const [];
  List<GradeItem> _grades = const [];
  String _revision = '';
  int _clock = 0;
  bool _cleared = false;
  final Map<String, String> _synced = {};
  final Set<String> _syncing = {};
  String? _lastMergeNote;
  bool _loaded = false;
  bool _schemaMigrated = false;
  SharedPreferences? _preferences;

  bool get schemaMigrated => _schemaMigrated;

  List<ScheduleCourse> get courses => List.unmodifiable(_courses);
  SemesterMeta? get semester => _semester;

  /// 缺少正式学期元数据时推算出的第 1 周周一（仅本机缓存，不写入 semester 参与同步）。
  /// 用户手动设置或导入的 [_semester] 始终优先于它。
  DateTime? get inferredSemesterStartMonday => _inferredStartMonday;
  List<ExamItem> get exams => List.unmodifiable(_exams);
  List<GradeItem> get grades => List.unmodifiable(_grades);
  bool get isEmpty => _courses.isEmpty && _exams.isEmpty && _grades.isEmpty;

  /// 当前版本；空字符串表示从未导入过。
  String get revision => _revision;

  /// 用户主动清空过（区别于「从来没有课表」）。
  bool get cleared => _cleared;

  /// 最近一次合并结果的说明，界面用来解释冲突处理。
  String? get lastMergeNote => _lastMergeNote;

  /// 该对端是否已经拿到当前版本。从未导入过（revision 为空）不算已同步。
  bool isSyncedWith(String peerId) =>
      _revision.isNotEmpty && _synced[peerId] == _revision;

  /// 对端正在同步中（界面可显示转圈）。
  bool isSyncing(String peerId) => _syncing.contains(peerId);

  static const defaultPeriods = [
    (510, 555),
    (560, 605),
    (625, 670),
    (675, 720),
    (870, 915),
    (920, 965),
    (985, 1030),
    (1035, 1080),
    (1170, 1215),
    (1225, 1270),
    (1280, 1325)
  ];
  List<(int, int)> _periods = defaultPeriods;
  List<(int, int)> get periods => List.unmodifiable(_periods);
  List<String> _practices = const [];
  List<String> get practices => List.unmodifiable(_practices);
  static const _practiceKey = 'schedule.practices.v1';
  static const _periodKey = 'schedule.periods.v1';
  static bool validPeriods(List<(int, int)> rows) {
    if (rows.isEmpty || rows.length > 24) return false;
    int end = 0;
    for (final (a, b) in rows) {
      if (a < end || a >= b || b > 1440) return false;
      end = b;
    }
    return true;
  }

  Future<void> setPeriods(List<(int, int)> rows) async {
    if (!validPeriods(rows)) throw const FormatException('时间需按先后排列，不能重叠');
    final prefs = _preferences ?? await SharedPreferences.getInstance();
    await prefs.setString(
        _periodKey,
        jsonEncode([
          for (final (a, b) in rows) [a, b]
        ]));
    _periods = List.of(rows);
    notifyListeners();
  }

  Future<String> edit(Map<String, dynamic> args) async {
    final kind = args['kind'], op = args['action'];
    final key = args['match'];
    if (kind == 'periods' && op == 'query') {
      return jsonEncode([
        for (final (a, b) in periods) [a, b]
      ]);
    }
    if (kind == 'semester' && op == 'query') {
      return jsonEncode(_semester?.toJson());
    }
    if (kind == 'semester' && op == 'set') {
      final monday = DateTime.tryParse('${args['date']}');
      if (monday == null || monday.weekday != 1) {
        throw const FormatException('请补充开学周周一的日期');
      }
      await setSemesterStartMonday(monday);
      return '开学日已更新';
    }
    if (kind == 'periods' && op == 'set') {
      final list = args['periods'] as List;
      await setPeriods(
          [for (final row in list) (row[0] as int, row[1] as int)]);
      return '作息已更新';
    }
    if (kind != 'course' && kind != 'exam') {
      throw const FormatException('未知编辑对象');
    }
    final course = kind == 'course';
    final rows = course
        ? [for (final c in _courses) c.toJson()]
        : [for (final e in _exams) e.toJson()];
    if (op == 'query') return jsonEncode(rows);
    if (!['add', 'update', 'delete'].contains(op)) {
      throw const FormatException('编辑方式无效');
    }
    Map<String, dynamic> old = {};
    if (op != 'add') {
      if (key is! Map || key.isEmpty) throw const FormatException('请先补齐匹配条件');
      final hits = rows
          .where((row) => key.keys.every((k) =>
              row.containsKey(k) && jsonEncode(row[k]) == jsonEncode(key[k])))
          .toList();
      if (hits.length != 1) throw const FormatException('没有唯一匹配，请向用户确认具体条目');
      old = hits.single;
      rows.remove(old);
    }
    if (op != 'delete') {
      final row = {...old, ...Map<String, dynamic>.from(args['value'] as Map)};
      final start = row['start'], end = row['end'];
      if (start is! int ||
          end is! int ||
          start < 0 ||
          start >= end ||
          end > 1440) {
        throw const FormatException('请补齐起止时间');
      }
      if (course) {
        if (ScheduleCourse.fromJson(row) == null ||
            row['weeks'] != null &&
                (row['weeks'] is! List ||
                    (row['weeks'] as List)
                        .any((w) => w is! int || w < 1 || w > 60))) {
          throw const FormatException('请核对课程、星期和周次');
        }
      } else if (ExamItem.fromJson(row) == null) {
        throw const FormatException('请核对考试和日期');
      }
      if (rows.any((r) => jsonEncode(r) == jsonEncode(row))) {
        throw const FormatException('条目已存在');
      }
      rows.add(row);
    }
    if (course) {
      final next = [for (final row in rows) ScheduleCourse.fromJson(row)!]
        ..sort(ScheduleParser.compareCourses);
      if (next.map((c) => c.id).toSet().length != next.length) {
        throw const FormatException('课程已存在');
      }
      _courses = next;
    } else {
      _exams = [for (final row in rows) ExamItem.fromJson(row)!]
        ..sort((a, b) => a.date.compareTo(b.date));
    }
    _cleared = _courses.isEmpty && _grades.isEmpty && _exams.isEmpty;
    _revision = _stamp();
    _synced.clear();
    await _persist();
    await _ensureInferredStartMonday();
    notifyListeners();
    return '编辑成功';
  }

  Future<void> load() async {
    final preferences = await SharedPreferences.getInstance();
    _preferences = preferences;
    _practices = preferences.getStringList(_practiceKey) ?? [];
    try {
      final rows =
          jsonDecode(preferences.getString(_periodKey) ?? '[]') as List;
      final periods = [for (final row in rows) (row[0] as int, row[1] as int)];
      if (validPeriods(periods)) _periods = periods;
    } catch (_) {
      _periods = defaultPeriods;
    }
    final raw = preferences.getString(_coursesKey);
    if (raw != null) {
      try {
        final list = jsonDecode(raw) as List<dynamic>;
        _courses = [
          for (final value in list)
            if (ScheduleCourse.fromJson(value) case final course?) course,
        ]..sort(ScheduleParser.compareCourses);
      } catch (_) {
        // 损坏的课表不应该阻止应用启动；下次导入会重写。
        _courses = const [];
      }
    }
    _revision = preferences.getString(_revisionKey) ?? '';
    if (_revision.isNotEmpty) _observe(_revision);
    _cleared = preferences.getBool(_clearedKey) ?? false;
    final semRaw = preferences.getString(_semesterKey);
    if (semRaw != null) {
      try {
        _semester = SemesterMeta.fromJson(jsonDecode(semRaw));
      } catch (_) {}
    }
    final inferredRaw = preferences.getString(_inferredStartMondayKey);
    if (inferredRaw != null) {
      final parsed = DateTime.tryParse(inferredRaw);
      if (parsed != null) {
        _inferredStartMonday = DateTime(parsed.year, parsed.month, parsed.day);
      }
    }
    final examsRaw = preferences.getString(_examsKey);
    if (examsRaw != null) {
      try {
        _exams = [
          for (final item in jsonDecode(examsRaw) as List)
            if (ExamItem.fromJson(item) case final exam?) exam,
        ];
      } catch (_) {}
    }
    final gradesRaw = preferences.getString(_gradesKey);
    if (gradesRaw != null) {
      try {
        _grades = [
          for (final item in jsonDecode(gradesRaw) as List)
            if (GradeItem.fromJson(item) case final grade?) grade,
        ];
      } catch (_) {}
    }
    final synced = preferences.getString(_syncedKey);
    if (synced != null) {
      try {
        (jsonDecode(synced) as Map<String, dynamic>).forEach((key, value) {
          if (value is String) _synced[key] = value;
        });
      } catch (_) {}
    }
    final storedVersion = preferences.getInt(_schemaVersionKey) ?? 1;
    var needsPersist = false;
    if (storedVersion < currentSchemaVersion) {
      final beforeCount = _courses.length;
      final beforeJson = jsonEncode([for (final c in _courses) c.toJson()]);
      _courses = _sanitizeAndDedupeCourses(_courses);
      final afterJson = jsonEncode([for (final c in _courses) c.toJson()]);
      _schemaMigrated =
          _courses.length != beforeCount || afterJson != beforeJson;
      needsPersist = true;
    }
    _loaded = true;
    if (needsPersist) {
      await _persist();
    } else {
      await preferences.setInt(_schemaVersionKey, currentSchemaVersion);
    }
    await _ensureInferredStartMonday();
    notifyListeners();
  }

  Future<void> _ensureInferredStartMonday({bool refresh = false}) async {
    if (_semester != null || _inferredStartMonday != null && !refresh) return;
    if (!_courses.any((c) => c.weeks.isNotEmpty)) return;
    final start = inferFallbackSemester(DateTime.now(), _courses).startMonday;
    final normalized = DateTime(start.year, start.month, start.day);
    _inferredStartMonday = normalized;
    final prefs = _preferences ?? await SharedPreferences.getInstance();
    _preferences = prefs;
    await prefs.setString(_inferredStartMondayKey, normalized.toIso8601String());
  }

  /// 采纳对端随载荷带来的推断第 1 周周一（仅在两端都没有正式学期
  /// 元数据时由 merge 调用），并立即落盘，避免下次启动又按本地日期重推。
  Future<void> _adoptInferredStartMonday(DateTime monday) async {
    _inferredStartMonday = monday;
    final prefs = _preferences ?? await SharedPreferences.getInstance();
    _preferences = prefs;
    await prefs.setString(_inferredStartMondayKey, monday.toIso8601String());
  }

  Future<void> _clearInferredStartMonday() async {
    _inferredStartMonday = null;
    await _preferences?.remove(_inferredStartMondayKey);
  }

  /// 清洗脏占位符并按 (规范化课名, 星期, 起止时间, 周次) 去重，保留教师/教室最完整的记录。
  static List<ScheduleCourse> _sanitizeAndDedupeCourses(
      List<ScheduleCourse> raw) {
    final map = <String, ScheduleCourse>{};
    for (final item in raw) {
      final cleaned = ScheduleCourse(
        name: item.name,
        weekday: item.weekday,
        start: item.start,
        end: item.end,
        room: item.room,
        weeks: item.weeks,
        teacher: item.teacher,
        credits: item.credits,
        note: item.note,
      );
      final key =
          '${courseLabel(cleaned.name)}|${cleaned.weekday}|${cleaned.start}|${cleaned.end}|${cleaned.weeks.join(",")}';
      final existing = map[key];
      if (existing == null) {
        map[key] = cleaned;
        continue;
      }
      final existingScore = (existing.teacher.isNotEmpty ? 1 : 0) +
          (existing.room.isNotEmpty ? 1 : 0);
      final cleanedScore = (cleaned.teacher.isNotEmpty ? 1 : 0) +
          (cleaned.room.isNotEmpty ? 1 : 0);
      if (cleanedScore > existingScore) {
        map[key] = cleaned;
      } else if (cleanedScore == existingScore) {
        final mergedTeacher =
            existing.teacher.isNotEmpty ? existing.teacher : cleaned.teacher;
        final mergedRoom =
            existing.room.isNotEmpty ? existing.room : cleaned.room;
        map[key] = ScheduleCourse(
          name: existing.name,
          weekday: existing.weekday,
          start: existing.start,
          end: existing.end,
          room: mergedRoom,
          weeks: existing.weeks,
          teacher: mergedTeacher,
          credits: existing.credits > 0 ? existing.credits : cleaned.credits,
          note: existing.note.isNotEmpty ? existing.note : cleaned.note,
        );
      }
    }
    return map.values.toList()..sort(ScheduleParser.compareCourses);
  }

  bool get _ready => _loaded;

  /// 导入整份课表（支持 CSV/TSV/HTML/XLSX 转出的文本，也支持 JSON 课表/考试/成绩）。
  /// 解析失败抛 [ScheduleImportException]，本地数据保持原样。
  Future<ScheduleImportResult> importText(String text) async {
    final trimmed = text.trimLeft();
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      return importBundle(parseScheduleJson(text));
    }
    if (trimmed.toUpperCase().startsWith('BEGIN:VCALENDAR')) {
      final courses = parseIcsCourses(text);
      if (courses.isEmpty) {
        throw const ScheduleImportException('ICS 里没有可导入的课程事件');
      }
      return importBundle(ScheduleImportBundle(courses: courses));
    }
    final parsed = ScheduleParser.parse(text);
    final before = {for (final course in _courses) course.id: course};
    final after = {for (final course in parsed) course.id: course};
    final added = after.keys.where((id) => !before.containsKey(id)).length;
    final removed = before.keys.where((id) => !after.containsKey(id)).length;
    final unchanged = after.length - added;
    _courses = parsed;
    _practices = const [];
    _exams = const [];
    _grades = const [];
    _cleared = parsed.isEmpty;
    _revision = _stamp();
    _synced.clear();
    await _persist();
    await _ensureInferredStartMonday(refresh: true);
    notifyListeners();
    return ScheduleImportResult(
      total: parsed.length,
      added: added,
      removed: removed,
      unchanged: unchanged,
    );
  }

  /// 导入 JSON 包：课程为空时保留原有课表；semester/exams/grades 缺省则不改动。
  Future<ScheduleImportResult> importBundle(ScheduleImportBundle bundle) async {
    final before = {for (final course in _courses) course.id: course};
    final next = bundle.courses.isEmpty ? _courses : bundle.courses;
    if (bundle.courses.isNotEmpty) _practices = bundle.practices;
    final after = {for (final course in next) course.id: course};
    final added = after.keys.where((id) => !before.containsKey(id)).length;
    final removed = before.keys.where((id) => !after.containsKey(id)).length;
    final unchanged = after.length - added;
    _courses = List.of(next)..sort(ScheduleParser.compareCourses);
    _cleared = _courses.isEmpty && _exams.isEmpty && _grades.isEmpty;
    if (bundle.semester != null) _semester = bundle.semester;
    if (bundle.exams != null) {
      _exams = List.of(bundle.exams!)
        ..sort((a, b) {
          final byDate = a.date.compareTo(b.date);
          if (byDate != 0) return byDate;
          final byStart = a.start.compareTo(b.start);
          return byStart != 0 ? byStart : a.course.compareTo(b.course);
        });
    }
    if (bundle.grades != null) _grades = List.of(bundle.grades!);
    _revision = _stamp();
    _synced.clear();
    await _persist();
    if (bundle.courses.isNotEmpty && bundle.semester == null) {
      await _ensureInferredStartMonday(refresh: true);
    } else {
      await _ensureInferredStartMonday();
    }
    notifyListeners();
    return ScheduleImportResult(
      total: _courses.length,
      added: added,
      removed: removed,
      unchanged: unchanged,
    );
  }

  /// 清空课表。保留 revision 递增，好让对端知道这是「主动删除」而不是「数据丢失」。
  Future<void> clear() async {
    _practices = const [];
    if (isEmpty) return;
    _courses = const [];
    _semester = null;
    _exams = const [];
    _grades = const [];
    _cleared = true;
    _revision = _stamp();
    _synced.clear();
    await _clearInferredStartMonday();
    await _persist();
    notifyListeners();
  }

  /// P1-2 修复：学期第一周周一不能永远靠「9 月/3 月第一个周一」去猜——不同学校的开学日
  /// 不一定落在当月第一个周一。这里给一个手动确认/修正入口：保留已识别的学期名称与总周数，
  /// 只覆盖起始周一，用户在课表页点一次就能让周视图对齐真实校历。
  Future<void> setSemesterStartMonday(DateTime monday) async {
    final normalized = DateTime(monday.year, monday.month, monday.day);
    final current = _semester;
    _semester = SemesterMeta(
      name: current?.name ?? '手动设置的学期',
      startMonday: normalized,
      totalWeeks: current?.totalWeeks ?? 20,
    );
    _revision = _stamp();
    _synced.clear();
    await _persist();
    notifyListeners();
  }

  String _stamp() {
    final now = DateTime.now().microsecondsSinceEpoch;
    _clock = now > _clock ? now : _clock + 1;
    return '${_clock.toString().padLeft(18, '0')}:$localDeviceId';
  }

  void _observe(String revision) {
    final stamp = int.tryParse(revision.split(':').first);
    if (stamp != null && stamp > _clock) _clock = stamp;
  }

  /// 版本比较：先比时间戳，相同时间戳再比设备 id（保证全序，两端结论一致）。
  static int compareRevision(String a, String b) {
    if (a == b) return 0;
    if (a.isEmpty) return -1;
    if (b.isEmpty) return 1;
    return a.compareTo(b);
  }

  /// 今天（1…7）与明天的课程，各自按时间排好。
  ({List<ScheduleCourse> today, List<ScheduleCourse> tomorrow}) upcoming(
      [DateTime? now]) {
    final today = now ?? DateTime.now();
    final todayIndex = today.weekday;
    final tomorrowIndex = todayIndex == 7 ? 1 : todayIndex + 1;
    List<ScheduleCourse> of(int weekday) => [
          for (final course in _courses)
            if (course.weekday == weekday) course,
        ]..sort(ScheduleParser.compareCourses);
    return (today: of(todayIndex), tomorrow: of(tomorrowIndex));
  }

  /// 本周全部课程，按星期与时间排好。
  List<ScheduleCourse> get thisWeek =>
      List.of(_courses)..sort(ScheduleParser.compareCourses);

  /// 内容指纹：用于判断两端是否已经一致，不受 revision 影响。
  String get contentDigest {
    final canonical = [
      for (final course
          in (_courses.toList()..sort(ScheduleParser.compareCourses)))
        '${course.name}\u0001${course.weekday}\u0001${course.start}'
            '\u0001${course.end}\u0001${course.room}'
            '\u0001${course.weeks.join(',')}\u0001${course.teacher}'
            '\u0001${course.credits}\u0001${course.note}',
      if (_practices.isNotEmpty) 'practices:\u0001${jsonEncode(_practices)}',
      'semester:\u0001${jsonEncode(_semester?.toJson())}',
      'exams:\u0001${jsonEncode([for (final e in _exams) e.toJson()])}',
      'grades:\u0001${jsonEncode([for (final g in _grades) g.toJson()])}',
    ].join('\u0002');
    return sha256.convert(utf8.encode(canonical)).toString();
  }

  /// 发给对端的载荷：只含课表本身，不带凭据、保险箱、收藏。
  Map<String, dynamic> payload() => {
        'revision': _revision,
        'digest': contentDigest,
        if (_practices.isNotEmpty) 'practices': _practices,
        'cleared': _cleared,
        'courses': [for (final course in _courses) course.toJson()],
        'semester': _semester?.toJson(),
        // 无正式学期元数据时，推断出的第 1 周周一必须随载荷一起走：
        // 它原本只存本机、从不参与同步，两台设备各自按本地日期推断，
        // 一旦差一周，同一组周次就会显示在不同的自然周上。
        if (_semester == null && _inferredStartMonday != null)
          'inferredStartMonday': _inferredStartMonday!.toIso8601String(),
        'exams': [for (final exam in _exams) exam.toJson()],
        'grades': [for (final grade in _grades) grade.toJson()],
      };

  /// 合并对端载荷。返回是否发生了改变。
  ///
  /// 三条规则：
  /// 1. 对端版本不比本地新 → 忽略（不会用旧数据盖掉新数据）。
  /// 2. 对端是空课表但没带 `cleared` 标记 → 视为数据异常，忽略
  ///    （不能用空数据覆盖有内容的课表）。
  /// 3. 否则整体采用对端课表，并在 [lastMergeNote] 里写清来源。
  Future<bool> merge(String peerId, Map<String, dynamic> incoming) async {
    final remoteRevision = incoming['revision'];
    final rawCourses = incoming['courses'];
    if (remoteRevision is! String || rawCourses is! List) return false;
    if (remoteRevision.length > 200) return false;
    _observe(remoteRevision);
    // 内容已经和本地一致：不管 revision 谁新，都记下「这个对端已拿到当前版本」，
    // 不重写数据、不弹出「以谁为准」的提示。
    final incomingDigest = incoming['digest'];
    if (incomingDigest is String && incomingDigest == contentDigest) {
      final changed = _synced[peerId] != _revision;
      _synced[peerId] = _revision;
      var adoptedInferred = false;
      // 内容一致但推断的第 1 周周一不一致时，按 revision 较新的一端收敛，
      // 否则两端会永远显示差一周（digest 不含推断值，光看内容发现不了）。
      if (_semester == null &&
          incoming['semester'] == null &&
          compareRevision(remoteRevision, _revision) > 0) {
        final rawInferred = incoming['inferredStartMonday'];
        final parsedInferred =
            rawInferred is String ? DateTime.tryParse(rawInferred) : null;
        if (parsedInferred != null) {
          final normalized = DateTime(
              parsedInferred.year, parsedInferred.month, parsedInferred.day);
          if (_inferredStartMonday != normalized) {
            await _adoptInferredStartMonday(normalized);
            adoptedInferred = true;
          }
        }
      }
      if (changed || adoptedInferred) {
        await _persist();
        notifyListeners();
      }
      return false;
    }
    final remoteCourses = <ScheduleCourse>[];
    for (final value in rawCourses) {
      final course = ScheduleCourse.fromJson(value);
      if (course == null) return false; // 结构不合法：整份拒绝，不半吞。
      remoteCourses.add(course);
    }
    remoteCourses.sort(ScheduleParser.compareCourses);
    final remoteCleared = incoming['cleared'] == true;
    final parsedExams = incoming['exams'] is List
        ? [
            for (final item in incoming['exams'] as List)
              if (ExamItem.fromJson(item) case final exam?) exam,
          ]
        : null;
    final parsedGrades = incoming['grades'] is List
        ? [
            for (final item in incoming['grades'] as List)
              if (GradeItem.fromJson(item) case final grade?) grade,
          ]
        : null;
    final SemesterMeta? parsedSemester = incoming.containsKey('semester')
        ? SemesterMeta.fromJson(incoming['semester'])
        : null;
    if (remoteCourses.isEmpty &&
        !remoteCleared &&
        (parsedExams?.isEmpty ?? true) &&
        (parsedGrades?.isEmpty ?? true)) {
      // 空数据且对方没有明确说「我清空了」：不覆盖本地。
      return false;
    }
    final order = compareRevision(remoteRevision, _revision);
    if (order <= 0) return false;
    final hadContent = _courses.isNotEmpty;
    // 合并远端课程时，若同一时段的远端记录缺失教师/教室而本地已有非空值，保留本地更完整字段避免回归空白。
    final mergedRemote = <ScheduleCourse>[];
    for (final rc in remoteCourses) {
      if (rc.teacher.isNotEmpty && rc.room.isNotEmpty) {
        mergedRemote.add(rc);
        continue;
      }
      ScheduleCourse? match;
      for (final lc in _courses) {
        if (courseLabel(lc.name) == courseLabel(rc.name) &&
            lc.weekday == rc.weekday &&
            lc.start == rc.start &&
            lc.end == rc.end) {
          match = lc;
          break;
        }
      }
      if (match == null) {
        mergedRemote.add(rc);
      } else {
        mergedRemote.add(ScheduleCourse(
          name: rc.name,
          weekday: rc.weekday,
          start: rc.start,
          end: rc.end,
          room: rc.room.isNotEmpty ? rc.room : match.room,
          weeks: rc.weeks,
          teacher: rc.teacher.isNotEmpty ? rc.teacher : match.teacher,
          credits: rc.credits,
          note: rc.note,
        ));
      }
    }
    _courses = _sanitizeAndDedupeCourses(mergedRemote);
    if (remoteCleared) {
      _semester = null;
    } else if (parsedSemester != null) {
      _semester = parsedSemester;
    }
    if (parsedExams != null) _exams = parsedExams;
    if (parsedGrades != null) _grades = parsedGrades;
    _cleared = remoteCleared;
    _revision = remoteRevision;
    _practices = [
      if (incoming['practices'] is List)
        for (final item in incoming['practices'] as List)
          if (item is String) item
    ];
    _synced[peerId] = remoteRevision;
    _lastMergeNote = remoteCourses.isEmpty
        ? '已按对端的清空操作清空课表'
        : hadContent
            ? '已用对端课表覆盖本地（对端修改更晚）'
            : '已同步对端课表';
    if (remoteCleared) {
      await _clearInferredStartMonday();
    } else if (parsedSemester == null && _semester == null) {
      // 远端胜出且两端都没有正式学期元数据：推断的第 1 周周一跟着胜出
      // 的一份走；对端没带（旧版本）才退回本地推断。
      final rawInferred = incoming['inferredStartMonday'];
      final parsedInferred =
          rawInferred is String ? DateTime.tryParse(rawInferred) : null;
      if (parsedInferred != null) {
        await _adoptInferredStartMonday(DateTime(
            parsedInferred.year, parsedInferred.month, parsedInferred.day));
      } else {
        await _ensureInferredStartMonday();
      }
    } else {
      await _ensureInferredStartMonday();
    }
    await _persist();
    notifyListeners();
    return true;
  }

  /// 标记已经和某对端同步到当前版本。
  Future<void> markSynced(String peerId) async {
    if (_synced[peerId] == _revision) return;
    _synced[peerId] = _revision;
    await _persist();
    notifyListeners();
  }

  void beginSync(String peerId) {
    if (_syncing.add(peerId)) notifyListeners();
  }

  void endSync(String peerId) {
    if (_syncing.remove(peerId)) notifyListeners();
  }

  /// 测试用：直接灌入课程（不经过 CSV）。
  @visibleForTesting
  Future<void> seedCourses(List<ScheduleCourse> courses,
      {String? revision}) async {
    _courses = List.of(courses)..sort(ScheduleParser.compareCourses);
    _cleared = _courses.isEmpty;
    _revision = revision ?? _stamp();
    _observe(_revision);
    _synced.clear();
    await _persist();
    await _ensureInferredStartMonday(refresh: true);
    notifyListeners();
  }

  Future<void> _persist() async {
    if (!_ready) return;
    await _preferences?.setStringList(_practiceKey, _practices);
    final preferences = _preferences;
    if (preferences == null) return;
    await preferences.setString(
      _coursesKey,
      jsonEncode([for (final course in _courses) course.toJson()]),
    );
    if (_semester == null) {
      await preferences.remove(_semesterKey);
    } else {
      await preferences.setString(
          _semesterKey, jsonEncode(_semester!.toJson()));
    }
    await preferences.setString(
        _examsKey, jsonEncode([for (final exam in _exams) exam.toJson()]));
    await preferences.setString(
        _gradesKey, jsonEncode([for (final grade in _grades) grade.toJson()]));
    await preferences.setString(_revisionKey, _revision);
    await preferences.setBool(_clearedKey, _cleared);
    await preferences.setString(_syncedKey, jsonEncode(_synced));
    await preferences.setInt(_schemaVersionKey, currentSchemaVersion);
  }
}
