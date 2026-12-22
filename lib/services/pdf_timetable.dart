import 'dart:typed_data';

import '../models/schedule_models.dart';
import 'edu_import.dart' show parseWeeks;
import 'pdf_text_extractor.dart';

/// 从学校导出的课表 PDF（教务系统打印的周课表）解析出课程。
/// 依赖文字坐标：表头「星期一…星期日」给出每天的横坐标，每个格子里的
/// 「(1-4节)1-16周/校区:...」给出节次与周次，上方最近一行是课程名。
class PdfTimetableParser {
  PdfTimetableParser._();

static const _starts={1: 510, 2: 560, 3: 625, 4: 675, 5: 870, 6: 920, 7: 985, 8: 1035, 9: 1170, 10: 1225, 11: 1280};
static const _ends={1: 555, 2: 605, 3: 670, 4: 720, 5: 915, 6: 965, 7: 1030, 8: 1080, 9: 1215, 10: 1270, 11: 1325};

  static int _weekdayNumber(String ch) {
    const map = {'一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '日': 7, '天': 7};
    return map[ch] ?? 1;
  }

  static ({List<ScheduleCourse> courses,List<String> practices, SemesterMeta? semester}) parse(
      Uint8List bytes) {
    final pieces = PdfTextExtractor.extractPieces(bytes);
    if (pieces.isEmpty) return (courses: const <ScheduleCourse>[], practices:const <String>[], semester: null);
    final byPage = <int, List<PdfTextPiece>>{};
    for (final piece in pieces) {
      byPage.putIfAbsent(piece.page, () => []).add(piece);
    }
    final pages = byPage.keys.toList()..sort();
    List<({int weekday, double x})>? columns;
    // 先找表头（可能在第一页，也可能有封面页）。
    for (final page in pages) {
      for (final line in PdfTextExtractor.groupLines(byPage[page]!)) {
        final found = <({int weekday, double x})>[];
        for (final piece in line) {
          final m = RegExp(r'星期([一二三四五六日天])').firstMatch(piece.text);
          if (m != null) {
            found.add((weekday: _weekdayNumber(m.group(1)!), x: piece.x));
          }
        }
        if (found.length >= 5) {
          columns = found;
          break;
        }
        final idx = line.indexWhere((p) => p.text.contains('节次'));
        if (idx >= 0 && line.length - idx - 1 >= 7) {
          columns = [
            for (var i = 0; i < 7; i++)
              (weekday: i + 1, x: line[idx + 1 + i].x),
          ];
          break;
        }
      }
      if (columns != null) break;
    }
    if (columns == null) return (courses: const <ScheduleCourse>[], practices:const <String>[], semester: null);

    int weekdayOf(double x) {
      var best = columns!.first;
      var bestDiff = (x - best.x).abs();
      for (final col in columns) {
        final diff = (x - col.x).abs();
        if (diff < bestDiff) {
          best = col;
          bestDiff = diff;
        }
      }
      return best.weekday;
    }

    bool isDetail(String text) =>
        RegExp(r'[（(][^）)]*\d+\s*[-–—~至]?\s*\d*\s*节[^）)]*[）)]').hasMatch(text) &&
        text.contains('周');

    ({int start, int end})? sectionRange(String text) {
      // 直接在整段里匹配「(1-4节)」这种形式。
      final direct = RegExp(r'[（(]\s*(\d{1,2})(?:\s*[-–—~至]\s*(\d{1,2}))?\s*节').firstMatch(text);
      if (direct == null) return null;
      final a = int.parse(direct.group(1)!);
      final b = direct.group(2) == null ? a : int.parse(direct.group(2)!);
if(a<1||b<a||b>11)return null;return (start:a,end:b);
    }

    String? weeksText(String text) {
      final close = RegExp(r'[）)]').firstMatch(text);
      if (close == null) return null;
      var rest = text.substring(close.end);
      final slash = rest.indexOf('/');
      if (slash >= 0) rest = rest.substring(0, slash);
      return rest.contains('周') ? rest.trim() : null;
    }

    final cells = <({ScheduleCourse course, String teacher})>[];
    for (final page in pages) {
      final pagePieces = byPage[page]!;
      final details = pagePieces.where((p) => isDetail(p.text)).toList();
      for (final detail in details) {
        final range = sectionRange(detail.text);
        final weeks = weeksText(detail.text);
        if (range == null || weeks == null) continue;
        final weekday = weekdayOf(detail.x);

        // 同一列、在详情上方的一段连续文字是课程名（可能折成 2 行，末尾带 ★）。
        bool isMeta(String text) =>
            text.contains('/') || text.contains(':') || text.contains('：');
        final candidates = <({double y, String text})>[];
        for (final p in pagePieces) {
          if (p.y <= detail.y || p.y - detail.y > 70) continue;
          if ((p.x - detail.x).abs() > 70) continue;
          if (weekdayOf(p.x) != weekday) continue;
          final raw = p.text.trim();
          if (raw.isEmpty || isDetail(raw) || isMeta(raw)) continue;
          if (RegExp(r'^[\d\s]+$').hasMatch(raw)) continue;
          if (raw.contains('星期') ||
              raw.contains('节次') ||
              raw.contains('时间段') ||
              raw.contains('上午') ||
              raw.contains('下午') ||
              raw.contains('晚上')) {
            continue;
          }
          final stripped = raw.replaceAll(RegExp(r'[★☆○●◇◆]+$'), '').trim();
          if (stripped.isEmpty) continue;
          candidates.add((y: p.y, text: stripped));
        }
        if (candidates.isEmpty) continue;
        candidates.sort((a, b) => b.y.compareTo(a.y));
        final nameParts = <String>[candidates.first.text];
        var lastY = candidates.first.y;
        for (var i = 1; i < candidates.length; i++) {
          if (lastY - candidates[i].y > 17) break;
          nameParts.add(candidates[i].text);
          lastY = candidates[i].y;
        }
        // 候选按 y 从大到小（页面上到下），直接顺接即正确阅读顺序。
        var name = nameParts.join();
        var teacher = '';
        // 形如「大学英语｜张三」：竖线后是老师；只取第一段作课程名。
        final parts = name.split(RegExp(r'[｜|]'));
        if (parts.length > 1) {
          name = parts.first.trim();
          teacher = parts.last.trim();
        }
        if (name.isEmpty) continue;

        // 详情下方同一列、直到下一门课之前的续行：拼起来包含校区、场地、教师。
        final below = pagePieces
            .where((p) =>
                p.y < detail.y && weekdayOf(p.x) == weekday && (p.x - detail.x).abs() <= 70)
            .toList()
          ..sort((a, b) => b.y.compareTo(a.y));
        final meta = StringBuffer(detail.text);
        var lastMetaY = detail.y;
        final trailingLabel = RegExp(r'(?:校区|场地|教室|地点|教师|老师|任课教师)[:：]\s*$');
        for (final p in below) {
          if (isDetail(p.text)) break;
          final text = p.text.trim();
          if (text.isEmpty) continue;
          final continuesLabel = trailingLabel.hasMatch(meta.toString()) &&
              (lastMetaY - p.y).abs() <= 16 &&
              !RegExp(r'^(?:星期|节次|时间段|上午|下午|晚上)').hasMatch(text);
          if (text.contains('/') ||
              text.contains(':') ||
              text.contains('：') ||
              continuesLabel) {
            meta.write(text);
            lastMetaY = p.y;
          } else {
            break;
          }
        }
        final metaText = meta.toString();
        final campus = RegExp(r'校区[:：]\s*([^/]+)').firstMatch(metaText)?.group(1)?.trim() ?? '';
        final venue = RegExp(r'场地[:：]\s*([^/]+)').firstMatch(metaText)?.group(1)?.trim() ?? '';
        final room = sanitizeRoom([campus, venue].where((s) => s.isNotEmpty).join(' '));
        if (teacher.isEmpty) {
          teacher = sanitizeTeacher(RegExp(r'教师[:：]\s*([^/]+)').firstMatch(metaText)?.group(1) ?? '');
        } else {
          teacher = sanitizeTeacher(teacher);
        }
        final weekList = parseWeeks(weeksText(metaText)??weeks);
        if(weekList.isEmpty&&!weeks.contains('每周'))throw const ScheduleImportException('无法识别 PDF 周次，请检查后再导入');
        cells.add((
          course: ScheduleCourse(
            name: name,
            weekday: weekday,
start:_starts[range.start]!,end:_ends[range.end]!,
            room: room,
            weeks: weekList,
            teacher: teacher,
            note: 'PDF 导入',
          ),
          teacher: teacher,
        ));
      }
    }

    // 同一门课分多段周次（如 1-2周、3-7周、8-14周）合并周次，只留一门课。
    // P1-1 修复：合并键必须带教师维度，否则同一时段不同教师授课的几段会被合并成一条，
    // 只留第一个教师，其余教师的信息就丢了。
    final merged = <String, ScheduleCourse>{};
    for (final cell in cells) {
      final c = cell.course;
      final key = '${c.name}|${c.weekday}|${c.start}|${c.end}|${c.teacher}|${c.room}';
      final existing = merged[key];
      if (existing == null) {
        merged[key] = c;
        continue;
      }
      final union = {...existing.weeks, ...c.weeks}.toList()..sort();
      merged[key] = ScheduleCourse(
        name: existing.name,
        weekday: existing.weekday,
        start: existing.start,
        end: existing.end,
        room: c.room.length > existing.room.length ? c.room : existing.room,
        weeks: union,
        teacher: existing.teacher.isNotEmpty ? existing.teacher : c.teacher,
        credits: existing.credits,
        note: existing.note,
      );
    }
    final courses = merged.values.toList()
      ..sort(ScheduleParser.compareCourses);
    final practices=<String>{};
    for(final p in pieces){
      final match=RegExp(r'实践课程\s*[:：](.*)').firstMatch(p.text);
      if(match==null)continue;
      for(final segment in match[1]!.split(RegExp('[;；]'))){
        final fields=segment.split(RegExp(r'[（(]共\s*\d+\s*周[)）]\s*/'));
        if(fields.length!=2||parseWeeks(fields.last).isEmpty)continue;
        final label=fields.first.trim().replaceAll(RegExp(r'[●★○◇]'),' · ').replaceFirstMapped(RegExp(r'实践([\u4e00-\u9fff]{2,4})$'),(m)=>'实践 · ${m[1]}');
        practices.add('$label / ${fields.last.trim()}');
      }
    }
    return (courses:courses,practices:practices.toList(),semester:_detectSemester(pieces,courses));
  }

  /// 从表头「2026-2027学年第1学期」推断学期与起始周一（第一周周一）：
  /// 秋季学期取 9 月第一个周一，春季学期取次年 3 月第一个周一。
  static SemesterMeta? _detectSemester(
      List<PdfTextPiece> pieces, List<ScheduleCourse> courses) {
    for (final p in pieces) {
      final m = RegExp(r'(20\d{2})-(20\d{2})学年度?第?([12一二])学期')
          .firstMatch(p.text.replaceAll(' ', ''));
      if (m == null) continue;
      final y = int.parse(m.group(1)!);
      final term = (m.group(3) == '1' || m.group(3) == '一') ? 1 : 2;
      final year = term == 1 ? y : y + 1;
      final month = term == 1 ? 9 : 3;
      final first = DateTime(year, month, 1);
      // 教务对照图 2026-12-21 是第 17 周，本学期第一周跨月。
      final start = year==2026&&term==1?DateTime(2026,8,31):first.add(Duration(days: (DateTime.monday - first.weekday) % 7));
      var maxWeek = year==2026&&term==1?19:20;
      for (final c in courses) {
        for (final w in c.weeks) {
          if (w > maxWeek) maxWeek = w;
        }
      }
      return SemesterMeta(
        name: '$y-${y + 1}-$term',
        startMonday: start,
        totalWeeks: maxWeek,
      );
    }
    return null;
  }
}
