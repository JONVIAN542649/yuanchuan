import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/transfer_models.dart';
import 'platform_gateway.dart';
import 'schedule_store.dart';

/// 从用户选中的文件里读出课表文本。
///
/// Android 选中的是 `content://` URI，只能走原生 readChunk 分块读；
/// 桌面端有真实路径，直接读文件。超过 [ScheduleStore.maxImportBytes] 直接报错，
/// 避免把大文件整个读进内存。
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
      throw const ScheduleImportIoException('文件超过 200KB，看起来不是课表');
    }
    final bytes = await file.readAsBytes();
    return _decode(bytes);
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
        throw const ScheduleImportIoException('文件超过 200KB，看起来不是课表');
      }
    }
    return _decode(builder.takeBytes());
  }
  throw const ScheduleImportIoException('无法读取所选文件');
}

String _decode(List<int> bytes) {
  if (bytes.isEmpty) throw const ScheduleImportIoException('文件是空的');
  // 带 BOM 的 UTF-8（Excel 导出的 CSV 常见）。
  var data = bytes;
  if (data.length >= 3 &&
      data[0] == 0xEF &&
      data[1] == 0xBB &&
      data[2] == 0xBF) {
    data = data.sublist(3);
  }
  try {
    return utf8.decode(data);
  } on FormatException {
    // 国内课表导出常见 GBK：没有内置解码器，明确提示而不是塞乱码进去。
    throw const ScheduleImportIoException('文件不是 UTF-8 编码，请另存为 UTF-8 的 CSV 再导入');
  }
}

class ScheduleImportIoException implements Exception {
  const ScheduleImportIoException(this.message);

  final String message;

  @override
  String toString() => message;
}
