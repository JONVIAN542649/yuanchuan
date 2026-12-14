import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/screenshot_service.dart';

void main() {
  test('32 位 DIB 补文件头后偏移量与大小正确', () {
    final dib = ByteData(40 + 2 * 2 * 4)
      ..setUint32(0, 40, Endian.little)
      ..setInt32(4, 2, Endian.little)
      ..setInt32(8, 2, Endian.little)
      ..setUint16(12, 1, Endian.little)
      ..setUint16(14, 32, Endian.little)
      ..setUint32(16, 0, Endian.little);
    final bmp = ScreenshotService.dibToBmp(dib.buffer.asUint8List());
    final view = ByteData.sublistView(bmp);
    expect(bmp[0], 0x42);
    expect(bmp[1], 0x4D);
    expect(view.getUint32(2, Endian.little), bmp.length);
    expect(view.getUint32(10, Endian.little), 14 + 40);
  });

  test('BI_BITFIELDS 的 40 字节头要跳过 12 字节掩码', () {
    final dib = ByteData(40 + 12 + 16)
      ..setUint32(0, 40, Endian.little)
      ..setUint16(14, 32, Endian.little)
      ..setUint32(16, 3, Endian.little);
    final bmp = ScreenshotService.dibToBmp(dib.buffer.asUint8List());
    expect(ByteData.sublistView(bmp).getUint32(10, Endian.little), 14 + 52);
  });
}
