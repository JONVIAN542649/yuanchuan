import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/schedule_import.dart';

Uint8List _buildMinimalZip(Map<String, Uint8List> files) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  var count = 0;

  for (final entry in files.entries) {
    final nameBytes = utf8.encode(entry.key);
    final data = entry.value;
    final offset = out.length;

    final local = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(8, 0, Endian.little) // store
      ..setUint32(18, data.length, Endian.little)
      ..setUint32(22, data.length, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little);
    out.add(local.buffer.asUint8List());
    out.add(nameBytes);
    out.add(data);

    final cd = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(10, 0, Endian.little) // store
      ..setUint32(20, data.length, Endian.little)
      ..setUint32(24, data.length, Endian.little)
      ..setUint16(28, nameBytes.length, Endian.little)
      ..setUint32(42, offset, Endian.little);
    central.add(cd.buffer.asUint8List());
    central.add(nameBytes);
    count++;
  }

  final cdOffset = out.length;
  final cdBytes = central.takeBytes();
  out.add(cdBytes);

  final eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, count, Endian.little)
    ..setUint16(10, count, Endian.little)
    ..setUint32(12, cdBytes.length, Endian.little)
    ..setUint32(16, cdOffset, Endian.little);
  out.add(eocd.buffer.asUint8List());
  return out.takeBytes();
}

void main() {
  test('支持 UTF-8 BOM 与 UTF-16 LE 课表文本', () async {
    final utf8Bom = Uint8List.fromList([
      0xEF,
      0xBB,
      0xBF,
      ...utf8.encode('课程,星期,节次\n高等数学,周一,1-2\n'),
    ]);
    expect(await decodeScheduleBytes(utf8Bom), contains('高等数学,周一,1-2'));

    const raw = '课程,星期,节次\n大学物理,周二,3-4\n';
    final utf16Le = BytesBuilder()..add([0xFF, 0xFE]);
    for (final unit in raw.codeUnits) {
      utf16Le.add([unit & 0xFF, (unit >> 8) & 0xFF]);
    }
    expect(
      await decodeScheduleBytes(utf16Le.takeBytes()),
      contains('大学物理,周二,3-4'),
    );
  });

  test('支持 GB18030/GBK 编码课表（含 Windows 原生与注入解码器）', () async {
    // "课程" in GBK: BF CE B3 CC
    final gbkSample = Uint8List.fromList([0xBF, 0xCE, 0xB3, 0xCC, 0x2C, 0x41]);
    if (Platform.isWindows) {
      expect(await decodeScheduleBytes(gbkSample), '课程,A');
    }
    expect(
      await decodeScheduleBytes(
        gbkSample,
        gbDecoder: (bytes) async => '课程,A',
      ),
      '课程,A',
    );
  });

  test('支持 .xlsx 工作表与 HTML 表格导出，拒绝旧版二进制 .xls', () async {
    final shared = utf8.encode(
      '<sst><si><t>课程</t></si><si><t>星期</t></si><si><t>线代</t></si><si><t>周三</t></si></sst>',
    );
    final sheet = utf8.encode(
      '<worksheet><sheetData>'
      '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>'
      '<row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2" t="s"><v>3</v></c></row>'
      '</sheetData></worksheet>',
    );
    final xlsx = _buildMinimalZip({
      'xl/sharedStrings.xml': Uint8List.fromList(shared),
      'xl/worksheets/sheet1.xml': Uint8List.fromList(sheet),
    });
    final csv = await decodeScheduleBytes(xlsx);
    expect(csv, '课程,星期\n线代,周三');

    final styles = utf8.encode(
      '<styleSheet><numFmts><numFmt numFmtId="164" formatCode="hh:mm"/></numFmts>'
      '<cellXfs><xf numFmtId="0"/><xf numFmtId="164"/></cellXfs></styleSheet>',
    );
    final timedSheet = utf8.encode(
      '<worksheet><sheetData>'
      '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>'
      '<row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2" s="1"><v>0.3541666667</v></c></row>'
      '</sheetData></worksheet>',
    );
    final timedXlsx = _buildMinimalZip({
      'xl/sharedStrings.xml': Uint8List.fromList(shared),
      'xl/styles.xml': Uint8List.fromList(styles),
      'xl/worksheets/sheet1.xml': Uint8List.fromList(timedSheet),
    });
    expect(await decodeScheduleBytes(timedXlsx), '课程,星期\n线代,08:30');

    final html = utf8.encode(
      '<table><tr><th>课程</th><th>时间</th></tr>'
      '<tr><td>数据结构</td><td>周四 1-2</td></tr></table>',
    );
    expect(await decodeScheduleBytes(html), '课程,时间\n数据结构,周四 1-2');

    final oldXls = Uint8List.fromList([
      0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0x00, 0x00,
    ]);
    await expectLater(
      decodeScheduleBytes(oldXls),
      throwsA(isA<ScheduleImportIoException>()),
    );
  });
}
