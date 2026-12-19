import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// PDF 里的一段已定位文字。
class PdfTextPiece {
  const PdfTextPiece(this.page, this.x, this.y, this.text, this.fontSize);
  final int page;
  final double x;
  final double y;
  final String text;
  final double fontSize;
}

/// 纯 Dart 的 PDF 文字抽取（不引入原生依赖），支持：
/// - FlateDecode 压缩流；
/// - Tm/Td 文本定位与 Tj/TJ/引号 显示操作；
/// - UniGB-UCS2-H / UTF16 等双字节 Unicode 编码；
/// - ToUnicode CMap（bfchar/bfrange）。
class PdfTextExtractor {
  PdfTextExtractor._();

  static final RegExp _objRe = RegExp(r'(\d+)\s+\d+\s+obj\b');

  /// 抽取带坐标的文字片段（按内容流顺序，每页独立）。
  static List<PdfTextPiece> extractPieces(Uint8List bytes) {
    final latin = String.fromCharCodes(bytes);
    final twoByte = _isTwoByteUnicode(latin);
    final objects = _readObjects(latin);
    final decoded = <String, String>{};
    final cmaps = <String, Map<int, String>>{};
    for (final entry in objects.entries) {
      final text = _decodeObjectContent(entry.value);
      decoded[entry.key] = text;
      if (text.contains('beginbfchar') || text.contains('beginbfrange')) {
        final map = _parseToUnicode(text);
        if (map.isNotEmpty) cmaps[entry.key] = map;
      }
    }
    final fallbackMap = cmaps.isEmpty
        ? const <int, String>{}
        : cmaps.values.reduce((a, b) => a.length >= b.length ? a : b);
    // 只保留像内容流的对象（同时出现在 CMap 对象里的 BT 不是正文）。
    final pieces = <PdfTextPiece>[];
    var page = 0;
    for (final entry in decoded.entries) {
      final body = entry.value;
      if (body.contains('beginbfchar') || body.contains('beginbfrange')) {
        continue;
      }
      if (!body.contains('BT') || !body.contains('Tj') && !body.contains('TJ')) {
        continue;
      }
      final cmap = cmaps[entry.key] ?? fallbackMap;
      final parsed = _parseContentStream(
          body, page, twoByte, cmap, entry.key);
      if (parsed.isEmpty) continue;
      pieces.addAll(parsed);
      page++;
    }
    return pieces;
  }

  /// 抽取整份 PDF 的可见文字（按行拼，行内用制表符分列）。
  static String extract(Uint8List bytes) {
    final pieces = extractPieces(bytes);
    if (pieces.isEmpty) return '';
    return groupLines(pieces).map((row) => row.map((p) => p.text).join('\t')).join('\n');
  }

  /// 把文字片段按页 + y 坐标（容差 3）聚成行；行按从上到下，行内按 x 从左到右。
  static List<List<PdfTextPiece>> groupLines(List<PdfTextPiece> pieces,
      {double tolerance = 3}) {
    final rows = <({int page, double y, List<PdfTextPiece> items})>[];
    final sorted = List<PdfTextPiece>.of(pieces)
      ..sort((a, b) {
        final byPage = a.page.compareTo(b.page);
        if (byPage != 0) return byPage;
        final byY = b.y.compareTo(a.y);
        return byY != 0 ? byY : a.x.compareTo(b.x);
      });
    for (final piece in sorted) {
      var placed = false;
      for (final row in rows) {
        if (row.page == piece.page && (row.y - piece.y).abs() <= tolerance) {
          row.items.add(piece);
          placed = true;
          break;
        }
      }
      if (!placed) rows.add((page: piece.page, y: piece.y, items: [piece]));
    }
    rows.sort((a, b) {
      final byPage = a.page.compareTo(b.page);
      return byPage != 0 ? byPage : b.y.compareTo(a.y);
    });
    for (final row in rows) {
      row.items.sort((a, b) => a.x.compareTo(b.x));
    }
    return [for (final row in rows) row.items];
  }

  static bool _isTwoByteUnicode(String latin) =>
      latin.contains('UniGB-UCS2-H') ||
      latin.contains('UniGB-UTF16-H') ||
      latin.contains('UniCNS-UCS2-H') ||
      latin.contains('UniCNS-UTF16-H') ||
      latin.contains('UniJIS-UCS2-H') ||
      latin.contains('UniKS-UCS2-H');

  static Map<String, String> _readObjects(String latin) {
    final result = <String, String>{};
    final matches = _objRe.allMatches(latin).toList();
    for (var i = 0; i < matches.length; i++) {
      final m = matches[i];
      final start = m.end;
      // 对象到下一个对象头或 endobj 结束；含 stream 时要跳过二进制直到 endstream。
      var end = latin.indexOf('endobj', start);
      if (end < 0) continue;
      final streamAt = latin.indexOf('stream', start);
      if (streamAt >= 0 && streamAt < end) {
        final endStream = latin.indexOf('endstream', streamAt);
        if (endStream >= 0) {
          final after = latin.indexOf('endobj', endStream);
          if (after >= 0) end = after;
        }
      }
      result[m.group(1)!] = latin.substring(start, end);
    }
    return result;
  }

  static String _decodeObjectContent(String body) {
    final streamStart = body.indexOf('stream');
    if (streamStart < 0) return body;
    var dataStart = streamStart + 6;
    if (dataStart < body.length && body.codeUnitAt(dataStart) == 13) dataStart++;
    if (dataStart < body.length && body.codeUnitAt(dataStart) == 10) dataStart++;
    final streamEnd = body.lastIndexOf('endstream');
    if (streamEnd <= dataStart) return body;
    final dict = body.substring(0, streamStart);
    final raw = Uint8List.fromList(body.codeUnits.sublist(dataStart, streamEnd));
    if (dict.contains('FlateDecode')) {
      try {
        final decoded = ZLibCodec().decode(raw);
        return String.fromCharCodes(decoded);
      } catch (_) {
        return '';
      }
    }
    return String.fromCharCodes(raw);
  }

  static Map<int, String> _parseToUnicode(String cmap) {
    final map = <int, String>{};
    final bfchar = RegExp(r'beginbfchar(.*?)endbfchar', dotAll: true);
    final pair = RegExp(r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>');
    for (final block in bfchar.allMatches(cmap)) {
      for (final m in pair.allMatches(block.group(1) ?? '')) {
        final code = int.parse(m.group(1)!, radix: 16);
        map[code] = _utf16BeToText(m.group(2)!);
      }
    }
    final bfrange = RegExp(r'beginbfrange(.*?)endbfrange', dotAll: true);
    final range = RegExp(
        r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*(?:<([0-9A-Fa-f]+)>|\[(.*?)\])',
        dotAll: true);
    for (final block in bfrange.allMatches(cmap)) {
      for (final m in range.allMatches(block.group(1) ?? '')) {
        final lo = int.parse(m.group(1)!, radix: 16);
        final hi = int.parse(m.group(2)!, radix: 16);
        if (hi < lo || hi - lo > 65535) continue;
        final single = m.group(3);
        if (single != null) {
          final base = _utf16BeToText(single);
          if (base.isEmpty) continue;
          final baseCode = base.codeUnitAt(0);
          for (var code = lo; code <= hi; code++) {
            map[code] = String.fromCharCode(baseCode + (code - lo));
          }
        } else {
          final items = RegExp(r'<([0-9A-Fa-f]+)>')
              .allMatches(m.group(4) ?? '')
              .map((e) => _utf16BeToText(e.group(1)!))
              .toList();
          for (var i = 0; i < items.length && lo + i <= hi; i++) {
            map[lo + i] = items[i];
          }
        }
      }
    }
    return map;
  }

  static String _utf16BeToText(String hex) {
    final codes = <int>[];
    for (var i = 0; i + 4 <= hex.length; i += 4) {
      codes.add(int.parse(hex.substring(i, i + 4), radix: 16));
    }
    if (codes.isEmpty && hex.length == 2) {
      codes.add(int.parse(hex, radix: 16));
    }
    return String.fromCharCodes(codes);
  }

  static List<PdfTextPiece> _parseContentStream(
    String content,
    int page,
    bool twoByte,
    Map<int, String> cmap,
    String objectId,
  ) {
    final pieces = <PdfTextPiece>[];
    final bt = RegExp(r'\bBT\b([\s\S]*?)\bET\b');
    for (final block in bt.allMatches(content)) {
      final tokens = _scan(block.group(1)!);
      final operands = <Object>[];
      var x = 0.0;
      var y = 0.0;
      var fontSize = 12.0;
      void emit(Object? value) {
        final bytes = value is _PdfBytes ? value.bytes : null;
        if (bytes == null || bytes.isEmpty) return;
        final text = _decodeText(bytes, twoByte, cmap);
        if (text.trim().isEmpty) return;
        pieces.add(PdfTextPiece(page, x, y, text, fontSize));
      }

      for (final token in tokens) {
        if (token is _Op) {
          switch (token.name) {
            case 'Tm':
              if (operands.length >= 6) {
                x = (operands[operands.length - 2] as num).toDouble();
                y = (operands[operands.length - 1] as num).toDouble();
              }
              break;
            case 'Td':
            case 'TD':
              if (operands.length >= 2) {
                x += (operands[operands.length - 2] as num).toDouble();
                y += (operands[operands.length - 1] as num).toDouble();
              }
              break;
            case 'Tf':
              if (operands.isNotEmpty && operands.last is num) {
                fontSize = (operands.last as num).toDouble();
              }
              break;
            case 'Tj':
              if (operands.isNotEmpty) emit(operands.last);
              break;
            case "'":
              y -= fontSize * 1.2;
              if (operands.isNotEmpty) emit(operands.last);
              break;
            case '"':
              y -= fontSize * 1.2;
              if (operands.isNotEmpty) emit(operands.last);
              break;
            case 'TJ':
              if (operands.isNotEmpty && operands.last is List) {
                final parts = <int>[];
                for (final item in operands.last as List) {
                  if (item is _PdfBytes) parts.addAll(item.bytes);
                }
                emit(_PdfBytes(parts));
              }
              break;
          }
          operands.clear();
        } else {
          operands.add(token);
        }
      }
    }
    return pieces;
  }

  static List<Object> _scan(String s) {
    final out = <Object>[];
    var i = 0;
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 || c == 0x0C || c == 0x00) {
        i++;
        continue;
      }
      if (c == 0x28) {
        final bytes = <int>[];
        var depth = 1;
        i++;
        while (i < s.length && depth > 0) {
          final ch = s.codeUnitAt(i);
          if (ch == 0x5C) {
            i++;
            if (i >= s.length) break;
            final esc = s[i];
            final escCode = s.codeUnitAt(i);
            if (escCode == 0x6E) { bytes.add(10); i++; }
            else if (escCode == 0x72) { bytes.add(13); i++; }
            else if (escCode == 0x74) { bytes.add(9); i++; }
            else if (escCode == 0x62) { bytes.add(8); i++; }
            else if (escCode == 0x66) { bytes.add(12); i++; }
            else if (escCode == 0x0D) { i++; if (i < s.length && s.codeUnitAt(i) == 0x0A) i++; }
            else if (escCode == 0x0A) { i++; }
            else if (escCode >= 0x30 && escCode <= 0x37) {
              var oct = esc;
              i++;
              while (i < s.length && oct.length < 3 && s.codeUnitAt(i) >= 0x30 && s.codeUnitAt(i) <= 0x37) {
                oct += s[i++];
              }
              bytes.add(int.parse(oct, radix: 8) & 0xFF);
            } else { bytes.add(escCode); i++; }
          } else if (ch == 0x28) {
            depth++;
            bytes.add(ch);
            i++;
          } else if (ch == 0x29) {
            depth--;
            if (depth > 0) bytes.add(ch);
            i++;
          } else {
            bytes.add(ch);
            i++;
          }
        }
        out.add(_PdfBytes(bytes));
        continue;
      }
      if (c == 0x3C) {
        if (i + 1 < s.length && s.codeUnitAt(i + 1) == 0x3C) {
          // 字典 << >>：跳过。
          i += 2;
          continue;
        }
        final end = s.indexOf('>', i + 1);
        if (end < 0) break;
        final hex = s.substring(i + 1, end).replaceAll(RegExp(r'\s'), '');
        final bytes = <int>[];
        final usable = hex.length - (hex.length.isOdd ? 1 : 0);
        for (var j = 0; j + 2 <= usable; j += 2) {
          bytes.add(int.parse(hex.substring(j, j + 2), radix: 16));
        }
        out.add(_PdfBytes(bytes));
        i = end + 1;
        continue;
      }
      if (c == 0x5B) {
        final arr = <Object>[];
        var depth = 1;
        var start = i + 1;
        i++;
        while (i < s.length && depth > 0) {
          final ch = s.codeUnitAt(i);
          if (ch == 0x5B) depth++;
          if (ch == 0x5D) {
            depth--;
            if (depth == 0) {
              arr.addAll(_scan(s.substring(start, i)));
              break;
            }
          }
          if (ch == 0x28) {
            // 跳过字符串里的方括号。
            var d = 1;
            i++;
            while (i < s.length && d > 0) {
              final c2 = s.codeUnitAt(i);
              if (c2 == 0x5C) { i += 2; continue; }
              if (c2 == 0x28) d++;
              if (c2 == 0x29) d--;
              i++;
            }
            continue;
          }
          i++;
        }
        out.add(arr);
        continue;
      }
      if (c == 0x2F) {
        // 名字对象 /F1：读到分隔符为止，存成操作数里的占位（Tf 只取后面的字号）。
        final start = i;
        i++;
        while (i < s.length) {
          final ch = s.codeUnitAt(i);
          if (ch == 0x20 || ch == 0x0A || ch == 0x0D || ch == 0x09 || ch == 0x2F || ch == 0x5B || ch == 0x5D || ch == 0x3C || ch == 0x3E || ch == 0x28 || ch == 0x29) break;
          i++;
        }
        out.add(_Name(s.substring(start, i)));
        continue;
      }
      if ((c >= 0x30 && c <= 0x39) || c == 0x2B || c == 0x2D || c == 0x2E) {
        final start = i;
        i++;
        while (i < s.length) {
          final ch = s.codeUnitAt(i);
          if ((ch >= 0x30 && ch <= 0x39) || ch == 0x2E) { i++; } else { break; }
        }
        final value = double.tryParse(s.substring(start, i));
        if (value != null) out.add(value);
        continue;
      }
      // 操作符或其它关键字。
      final start = i;
      i++;
      while (i < s.length) {
        final ch = s.codeUnitAt(i);
        if (ch == 0x20 || ch == 0x0A || ch == 0x0D || ch == 0x09 || ch == 0x0C || ch == 0x00 || ch == 0x28 || ch == 0x29 || ch == 0x5B || ch == 0x5D || ch == 0x3C || ch == 0x3E || ch == 0x2F) break;
        i++;
      }
      out.add(_Op(s.substring(start, i)));
    }
    return out;
  }

  static String _decodeText(List<int> bytes, bool twoByte, Map<int, String> cmap) {
    if (cmap.isNotEmpty) {
      final buffer = StringBuffer();
      for (var i = 0; i < bytes.length;) {
        int code;
        if (i + 1 < bytes.length) {
          code = (bytes[i] << 8) | bytes[i + 1];
        } else {
          code = bytes[i];
        }
        final mapped = cmap[code];
        if (mapped != null) {
          buffer.write(mapped);
          i += 2;
          continue;
        }
        if (twoByte) {
          buffer.write(String.fromCharCode(code));
          i += 2;
          continue;
        }
        // CMap 是单字节的兜底。
        final single = cmap[bytes[i]];
        if (single != null) {
          buffer.write(single);
        } else if (bytes[i] >= 32) {
          buffer.writeCharCode(bytes[i]);
        }
        i++;
      }
      return buffer.toString();
    }
    if (twoByte) {
      final buffer = StringBuffer();
      for (var i = 0; i + 1 < bytes.length; i += 2) {
        buffer.writeCharCode((bytes[i] << 8) | bytes[i + 1]);
      }
      return buffer.toString();
    }
    try {
      return utf8.decode(bytes);
    } catch (_) {
      return String.fromCharCodes(bytes.where((b) => b >= 32 || b == 10));
    }
  }
}

class _Op {
  const _Op(this.name);
  final String name;
}

class _Name {
  const _Name(this.value);
  final String value;
}

class _PdfBytes {
  const _PdfBytes(this.bytes);
  final List<int> bytes;
}
