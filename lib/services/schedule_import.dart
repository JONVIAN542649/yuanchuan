import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../models/transfer_models.dart';
import 'pdf_timetable.dart';
import 'platform_gateway.dart';
import 'schedule_store.dart';

/// 从用户选中的文件里读出课表文本。
///
/// Android 选中的是 `content://` URI，只能走原生 readChunk 分块读；
/// 桌面端有真实路径，直接读文件。支持 UTF-8 / UTF-16 / GB18030(GBK) /
/// `.xlsx` 工作表与 HTML 课表，超过 [ScheduleStore.maxImportBytes] 直接报错。
Future<String> readScheduleFile(
    PlatformGateway gateway, TransferItem item) async {
  const limit = ScheduleStore.maxImportBytes;
  final path = item.path;
  if (path != null) {
    final file = File(path);
    if (!file.existsSync()) {
      throw const ScheduleImportIoException('文件不存在或已被移动');
    }
    final length = file.lengthSync();
    if (length > limit) {
      throw const ScheduleImportIoException('文件超过 2MB，看起来不是课表');
    }
    final bytes = await file.readAsBytes();
    return decodeScheduleBytes(
      bytes,
      gbDecoder: gateway.isAndroid ? gateway.decodeGb18030 : null,
    );
  }
  if (item.uri != null) {
    final builder = BytesBuilder();
    var offset = 0;
    while (true) {
      final chunk = await gateway.readChunk(item, offset, 32 * 1024);
      if (chunk.isEmpty) break;
      builder.add(chunk);
      offset += chunk.length;
      if (offset > limit) {
        throw const ScheduleImportIoException('文件超过 2MB，看起来不是课表');
      }
    }
    return decodeScheduleBytes(
      builder.takeBytes(),
      gbDecoder: gateway.isAndroid ? gateway.decodeGb18030 : null,
    );
  }
  throw const ScheduleImportIoException('无法读取所选文件');
}

/// 将任意支持的课表文件字节解码为标准文本（CSV/JSON/ICS）。
Future<String> decodeScheduleBytes(
  List<int> bytes, {
  Future<String?> Function(Uint8List)? gbDecoder,
}) async {
  if (bytes.isEmpty) throw const ScheduleImportIoException('文件是空的');
  final raw = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);

  // 旧版二进制 .xls (OLE2 Compound Document)
  if (raw.length >= 8 &&
      raw[0] == 0xD0 &&
      raw[1] == 0xCF &&
      raw[2] == 0x11 &&
      raw[3] == 0xE0 &&
      raw[4] == 0xA1 &&
      raw[5] == 0xB1 &&
      raw[6] == 0x1A &&
      raw[7] == 0xE1) {
    throw const ScheduleImportIoException(
        '旧版 .xls 二进制格式暂不支持，请在 Excel/WPS 中另存为 .xlsx 或 .csv 后导入');
  }

  // PDF（文字型）：抽文字后按表格文本继续解析。
  if (raw.length >= 5 &&
      raw[0] == 0x25 &&
      raw[1] == 0x50 &&
      raw[2] == 0x44 &&
      raw[3] == 0x46) {
    final parsed = PdfTimetableParser.parse(raw);
    if (parsed.courses.isEmpty) {
      throw const ScheduleImportIoException(
          'PDF 里没有识别到课表文字（可能是扫描图片或版式特殊），请导出为 Excel/CSV 后再导入');
    }
    return jsonEncode({
      'source': 'pdf-timetable',
      'practices': parsed.practices,
      'courses': [for (final course in parsed.courses) course.toJson()],
      if (parsed.semester != null) 'semester': parsed.semester!.toJson(),
    });
  }

  // .xlsx (ZIP 容器)
  if (raw.length >= 4 &&
      raw[0] == 0x50 &&
      raw[1] == 0x4B &&
      raw[2] == 0x03 &&
      raw[3] == 0x04) {
    return _extractXlsxCsv(raw);
  }

  // UTF-16 LE / BE BOM
  if (raw.length >= 2 && raw[0] == 0xFF && raw[1] == 0xFE) {
    return _postProcessText(_decodeUtf16(raw.sublist(2), littleEndian: true));
  }
  if (raw.length >= 2 && raw[0] == 0xFE && raw[1] == 0xFF) {
    return _postProcessText(_decodeUtf16(raw.sublist(2), littleEndian: false));
  }

  // UTF-8 BOM
  final utf8Slice = raw.length >= 3 &&
          raw[0] == 0xEF &&
          raw[1] == 0xBB &&
          raw[2] == 0xBF
      ? raw.sublist(3)
      : raw;
  try {
    return _postProcessText(utf8.decode(utf8Slice));
  } on FormatException {
    String? decoded;
    if (gbDecoder != null) {
      decoded = await gbDecoder(raw);
    } else if (Platform.isWindows) {
      decoded = _decodeWindowsCodePage(raw, 54936) ??
          _decodeWindowsCodePage(raw, 936);
    }
    if (decoded != null && decoded.isNotEmpty) {
      return _postProcessText(decoded);
    }
    throw const ScheduleImportIoException(
        '无法识别文件编码，请另存为 UTF-8 CSV 或 .xlsx 后导入');
  }
}

String _decodeUtf16(Uint8List bytes, {required bool littleEndian}) {
  final count = bytes.length ~/ 2;
  final units = Uint16List(count);
  for (var i = 0; i < count; i++) {
    final lo = bytes[i * 2];
    final hi = bytes[i * 2 + 1];
    units[i] = littleEndian ? (lo | (hi << 8)) : ((lo << 8) | hi);
  }
  return String.fromCharCodes(units);
}

typedef _MultiByteToWideCharNative = Int32 Function(
  Uint32 codePage,
  Uint32 dwFlags,
  Pointer<Uint8> lpMultiByteStr,
  Int32 cbMultiByte,
  Pointer<Uint16> lpWideCharStr,
  Int32 cchWideChar,
);
typedef _MultiByteToWideCharDart = int Function(
  int codePage,
  int dwFlags,
  Pointer<Uint8> lpMultiByteStr,
  int cbMultiByte,
  Pointer<Uint16> lpWideCharStr,
  int cchWideChar,
);

_MultiByteToWideCharDart? _winMultiByteToWideChar;

_MultiByteToWideCharDart get _multiByteToWideChar => _winMultiByteToWideChar ??=
    DynamicLibrary.open('kernel32.dll').lookupFunction<
        _MultiByteToWideCharNative,
        _MultiByteToWideCharDart>('MultiByteToWideChar');

String? _decodeWindowsCodePage(Uint8List bytes, int codePage) {
  if (bytes.isEmpty) return '';
  const mbErrInvalidChars = 0x00000008;
  final src = calloc<Uint8>(bytes.length);
  try {
    src.asTypedList(bytes.length).setAll(0, bytes);
    final needed = _multiByteToWideChar(
      codePage,
      mbErrInvalidChars,
      src,
      bytes.length,
      nullptr,
      0,
    );
    if (needed <= 0) return null;
    final dst = calloc<Uint16>(needed);
    try {
      final written = _multiByteToWideChar(
        codePage,
        mbErrInvalidChars,
        src,
        bytes.length,
        dst,
        needed,
      );
      if (written <= 0) return null;
      return String.fromCharCodes(dst.asTypedList(written));
    } finally {
      calloc.free(dst);
    }
  } finally {
    calloc.free(src);
  }
}

String _postProcessText(String text) {
  final lower = text.toLowerCase();
  if (lower.contains('<table') || lower.contains('<tr')) {
    final extracted = _extractHtmlTableCsv(text);
    if (extracted.isNotEmpty) return extracted;
  }
  return text;
}

String _extractHtmlTableCsv(String html) {
  final rows = <String>[];
  final rowPattern = RegExp(r'<tr\b[^>]*>(.*?)</tr>',
      caseSensitive: false, dotAll: true);
  final cellPattern = RegExp(r'<t[hd]\b[^>]*>(.*?)</t[hd]>',
      caseSensitive: false, dotAll: true);
  final tagPattern = RegExp(r'<[^>]+>');
  for (final rowMatch in rowPattern.allMatches(html)) {
    final cells = <String>[];
    for (final cellMatch in cellPattern.allMatches(rowMatch.group(1) ?? '')) {
      final raw = (cellMatch.group(1) ?? '')
          .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
          .replaceAll(tagPattern, '');
      cells.add(_csvCell(_decodeXmlEntities(raw).trim()));
    }
    if (cells.any((c) => c.isNotEmpty)) {
      rows.add(cells.join(','));
    }
  }
  return rows.join('\n');
}

String _extractXlsxCsv(Uint8List bytes) {
  final entries = _readZipEntries(bytes);
  final sheetName = entries.keys
      .where((k) =>
          k.startsWith('xl/worksheets/sheet') && k.endsWith('.xml'))
      .toList()
    ..sort();
  if (sheetName.isEmpty) {
    throw const ScheduleImportIoException('.xlsx 文件中没有找到工作表');
  }
  final sharedXml = entries['xl/sharedStrings.xml'];
  final sharedStrings =
      sharedXml != null ? _parseSharedStrings(utf8.decode(sharedXml)) : <String>[];
  final stylesXml = entries['xl/styles.xml'];
  final timeStyles =
      stylesXml != null ? _parseTimeStyleIndices(utf8.decode(stylesXml)) : <int>{};
  final sheetXml = utf8.decode(entries[sheetName.first]!);
  return _parseSheetXmlToCsv(sheetXml, sharedStrings, timeStyles: timeStyles);
}

Set<int> _parseTimeStyleIndices(String xml) {
  const builtinTimeIds = {18, 19, 20, 21, 22, 45, 46, 47};
  final customTimeIds = <int>{};
  final numFmtPattern = RegExp(r'<numFmt\b([^>]*)/?>');
  final numFmtIdAttr = RegExp(r'\bnumFmtId="(\d+)"');
  final formatCodeAttr = RegExp(r'\bformatCode="([^"]+)"');
  for (final m in numFmtPattern.allMatches(xml)) {
    final attrs = m.group(1) ?? '';
    final id = int.tryParse(numFmtIdAttr.firstMatch(attrs)?.group(1) ?? '');
    final rawCode = formatCodeAttr.firstMatch(attrs)?.group(1) ?? '';
    if (id == null) continue;
    final code = rawCode
        .toLowerCase()
        .replaceAll(RegExp(r'"[^"]*"'), '')
        .replaceAll(RegExp(r'\[[^\]]*\]'), '');
    if ((code.contains('h') || code.contains('mm:ss')) &&
        !code.contains('y') &&
        !code.contains('d')) {
      customTimeIds.add(id);
    }
  }
  final cellXfsMatch =
      RegExp(r'<cellXfs\b[^>]*>(.*?)</cellXfs>', dotAll: true).firstMatch(xml);
  if (cellXfsMatch == null) return <int>{};
  final result = <int>{};
  final xfPattern = RegExp(r'<xf\b([^>]*?)(?:/>|>.*?</xf>)', dotAll: true);
  var index = 0;
  for (final m in xfPattern.allMatches(cellXfsMatch.group(1) ?? '')) {
    final attrs = m.group(1) ?? '';
    final id = int.tryParse(numFmtIdAttr.firstMatch(attrs)?.group(1) ?? '');
    if (id != null && (builtinTimeIds.contains(id) || customTimeIds.contains(id))) {
      result.add(index);
    }
    index++;
  }
  return result;
}

String _formatExcelTimeSerial(String raw) {
  final value = double.tryParse(raw.trim());
  if (value == null || value.isNaN || value.isInfinite) return raw;
  final fraction = value - value.floorToDouble();
  final totalMinutes = (fraction * 1440.0).round() % 1440;
  final h = (totalMinutes ~/ 60).toString().padLeft(2, '0');
  final m = (totalMinutes % 60).toString().padLeft(2, '0');
  return '$h:$m';
}

Map<String, Uint8List> _readZipEntries(Uint8List bytes) {
  // Locate End of Central Directory (PK\x05\x06) from the tail.
  var eocd = -1;
  final minOffset = bytes.length > 65557 ? bytes.length - 65557 : 0;
  for (var i = bytes.length - 22; i >= minOffset; i--) {
    if (bytes[i] == 0x50 &&
        bytes[i + 1] == 0x4B &&
        bytes[i + 2] == 0x05 &&
        bytes[i + 3] == 0x06) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) {
    throw const ScheduleImportIoException('.xlsx 文件结构损坏');
  }
  final data = ByteData.sublistView(bytes);
  final cdOffset = data.getUint32(eocd + 16, Endian.little);
  final cdSize = data.getUint32(eocd + 12, Endian.little);
  if (cdOffset + cdSize > bytes.length) {
    throw const ScheduleImportIoException('.xlsx 文件目录损坏');
  }
  final entries = <String, Uint8List>{};
  var pos = cdOffset;
  final cdEnd = cdOffset + cdSize;
  while (pos + 46 <= cdEnd) {
    if (bytes[pos] != 0x50 ||
        bytes[pos + 1] != 0x4B ||
        bytes[pos + 2] != 0x01 ||
        bytes[pos + 3] != 0x02) {
      break;
    }
    final method = data.getUint16(pos + 10, Endian.little);
    final compressedSize = data.getUint32(pos + 20, Endian.little);
    final nameLen = data.getUint16(pos + 28, Endian.little);
    final extraLen = data.getUint16(pos + 30, Endian.little);
    final commentLen = data.getUint16(pos + 32, Endian.little);
    final localOffset = data.getUint32(pos + 42, Endian.little);
    final name = utf8.decode(
        bytes.sublist(pos + 46, pos + 46 + nameLen),
        allowMalformed: true);
    pos += 46 + nameLen + extraLen + commentLen;

    if (!name.endsWith('.xml')) continue;
    if (localOffset + 30 > bytes.length) continue;
    final lNameLen = data.getUint16(localOffset + 26, Endian.little);
    final lExtraLen = data.getUint16(localOffset + 28, Endian.little);
    final payloadStart = localOffset + 30 + lNameLen + lExtraLen;
    final payloadEnd = payloadStart + compressedSize;
    if (payloadEnd > bytes.length) continue;
    final payload = bytes.sublist(payloadStart, payloadEnd);
    if (method == 0) {
      entries[name] = payload;
    } else if (method == 8) {
      entries[name] =
          Uint8List.fromList(ZLibCodec(raw: true).decode(payload));
    }
  }
  return entries;
}

List<String> _parseSharedStrings(String xml) {
  final strings = <String>[];
  final siPattern = RegExp(r'<si\b[^>]*>(.*?)</si>', dotAll: true);
  final tPattern = RegExp(r'<t\b[^>]*>(.*?)</t>', dotAll: true);
  for (final si in siPattern.allMatches(xml)) {
    final buffer = StringBuffer();
    for (final t in tPattern.allMatches(si.group(1) ?? '')) {
      buffer.write(_decodeXmlEntities(t.group(1) ?? ''));
    }
    strings.add(buffer.toString());
  }
  return strings;
}

String _parseSheetXmlToCsv(
  String xml,
  List<String> sharedStrings, {
  Set<int> timeStyles = const {},
}) {
  final lines = <String>[];
  final rowPattern = RegExp(r'<row\b[^>]*>(.*?)</row>', dotAll: true);
  final cellPattern = RegExp(
    r'<c\b([^>]*)>(.*?)</c>',
    dotAll: true,
  );
  final refAttr = RegExp(r'\br="([A-Z]+)\d+"');
  final typeAttr = RegExp(r'\bt="([^"]+)"');
  final styleAttr = RegExp(r'\bs="(\d+)"');
  final vPattern = RegExp(r'<v\b[^>]*>(.*?)</v>', dotAll: true);
  final tPattern = RegExp(r'<t\b[^>]*>(.*?)</t>', dotAll: true);

  for (final rowMatch in rowPattern.allMatches(xml)) {
    final cells = <int, String>{};
    var maxCol = -1;
    var fallbackCol = 0;
    for (final cellMatch in cellPattern.allMatches(rowMatch.group(1) ?? '')) {
      final attrs = cellMatch.group(1) ?? '';
      final body = cellMatch.group(2) ?? '';
      final ref = refAttr.firstMatch(attrs)?.group(1);
      final col = ref != null ? _colIndex(ref) : fallbackCol;
      fallbackCol = col + 1;
      if (col > maxCol) maxCol = col;

      final type = typeAttr.firstMatch(attrs)?.group(1);
      var value = '';
      if (type == 's') {
        final idx = int.tryParse(vPattern.firstMatch(body)?.group(1)?.trim() ?? '');
        if (idx != null && idx >= 0 && idx < sharedStrings.length) {
          value = sharedStrings[idx];
        }
      } else if (type == 'inlineStr') {
        final buf = StringBuffer();
        for (final t in tPattern.allMatches(body)) {
          buf.write(_decodeXmlEntities(t.group(1) ?? ''));
        }
        value = buf.toString();
      } else {
        value = _decodeXmlEntities(vPattern.firstMatch(body)?.group(1) ?? '');
        final styleIdx =
            int.tryParse(styleAttr.firstMatch(attrs)?.group(1) ?? '');
        if (type == null && styleIdx != null && timeStyles.contains(styleIdx)) {
          value = _formatExcelTimeSerial(value);
        }
      }
      cells[col] = value.trim();
    }
    if (maxCol < 0) continue;
    final rowValues = [
      for (var c = 0; c <= maxCol; c++) _csvCell(cells[c] ?? ''),
    ];
    if (rowValues.any((v) => v.isNotEmpty)) {
      lines.add(rowValues.join(','));
    }
  }
  if (lines.isEmpty) {
    throw const ScheduleImportIoException('.xlsx 工作表里没有内容');
  }
  return lines.join('\n');
}

int _colIndex(String letters) {
  var col = 0;
  for (final code in letters.codeUnits) {
    col = col * 26 + (code - 64);
  }
  return col - 1;
}

String _csvCell(String value) {
  if (value.contains(',') || value.contains('"') || value.contains('\n')) {
    return '"${value.replaceAll('"', '""')}"';
  }
  return value;
}

String _decodeXmlEntities(String text) => text
    .replaceAll('&nbsp;', ' ')
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&apos;', "'");

class ScheduleImportIoException implements Exception {
  const ScheduleImportIoException(this.message);

  final String message;

  @override
  String toString() => message;
}
