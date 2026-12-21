import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/edu_import.dart';
import 'package:local_file_drop/services/pdf_timetable.dart';
import 'package:local_file_drop/services/schedule_import.dart';

String _hex(String text) {
  final b = StringBuffer('<');
  for (final unit in text.codeUnits) {
    b.write(unit.toRadixString(16).padLeft(4, '0'));
  }
  b.write('>');
  return b.toString();
}

String _text(double x, double y, String content) =>
    'BT /F1 12 Tf 1 0 0 1 $x $y Tm ${_hex(content)} Tj ET\n';

Uint8List _samplePdf() {
  final content = StringBuffer();
  final headers = {
    '星期一': 133.0,
    '星期二': 237.0,
    '星期三': 341.0,
    '星期四': 445.0,
    '星期五': 548.0,
    '星期六': 652.0,
    '星期日': 756.0,
  };
  headers.forEach((label, x) => content.write(_text(x, 521, label)));
  content.write(_text(21, 553, '2026-2027学年第1学期'));
  content.write(_text(104, 506, '物理实验'));
  content.write(_text(104, 493.5, '(1-4节)1-2周/校区:莲花街'));
  content.write(_text(104, 481.5, '校区/场地:莲34号实训楼'));
  content.write(_text(104, 469.5, '34208/教师:张乾/教学班:物理实验'));
  content.write(_text(208, 506, '大学英语（三）★'));
  content.write(_text(208, 493.5, '(1-2节)1-16周/校区:莲花街'));
  content.write(_text(208, 481.5, '校区/场地:莲4号教学楼'));
  content.write(_text(208, 469.5, '115/教师:李翠娟/教学班:大学英语'));
  final body = content.toString();
  final pdf = '%PDF-1.4\n'
      '1 0 obj\n<< /Type /Font /Encoding /UniGB-UCS2-H >>\nendobj\n'
      '2 0 obj\n<< /Length ${body.length} >>\nstream\n$body\nendstream\nendobj\n'
      '%%EOF\n';
  return Uint8List.fromList(pdf.codeUnits);
}

void main() {
  test('PDF 课表：按表头坐标与格内节次/周次解析课程、教室、教师', () async {
    final bytes = _samplePdf();
    final parsed = PdfTimetableParser.parse(bytes);
    expect(parsed.courses, hasLength(2));
    final physics = parsed.courses.first;
    expect(physics.name, '物理实验');
    expect(physics.weekday, 1);
    expect(physics.start, 510);
    expect(physics.end, 720);
    expect(physics.weeks, [1, 2]);
    expect(physics.room, contains('莲34号实训楼34208'));
    expect(physics.teacher, '张乾');
    final english = parsed.courses.last;
    expect(english.name, '大学英语（三）');
    expect(english.weekday, 2);
    expect(english.weeks, hasLength(16));
    expect(parsed.semester?.name, '2026-2027-1');
    expect(parsed.semester?.startMonday.weekday, DateTime.monday);
    expect(parsed.semester?.startMonday, DateTime(2026,8,31));

    final decoded = await decodeScheduleBytes(bytes);
    expect(decoded, contains('"source":"pdf-timetable"'));
    expect(decoded, contains('物理实验'));
    expect(decoded, contains('"semester"'));
  });

  test('PDF 里同门课多段周次合并；单双周文本解析正确', () {
    expect(parseWeeks('5-7周(单),8周'), [5, 7, 8]);
    expect(parseWeeks('1-15周,17-19周'), [
      1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 17, 18, 19,
    ]);
  });
}
