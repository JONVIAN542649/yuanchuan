import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/remote_cursor.dart';

void main() {
  test('RemoteCursor never replaces the Windows system cursor', () {
    final code = File('lib/services/remote_cursor.dart')
        .readAsLinesSync()
        .where((line) {
          final trimmed = line.trimLeft();
          return !trimmed.startsWith('//');
        })
        .join('\n');
    // 远控启动时替换系统指针会把本机光标撑成固定尺寸，断开/重连后与系统设置不一致。
    for (final banned in [
      'SetSystemCursor',
      'CreateIconIndirect',
      'LoadCursor',
      'CreateDIBSection',
    ]) {
      expect(code.contains(banned), isFalse,
          reason: 'remote_cursor.dart 不应再调用 $banned');
    }
  });

  test('legacy marker path stays in the Apollo state directory', () {
    final path = RemoteCursor.markerFile().path;
    expect(path.endsWith('.cursor_active'), isTrue);
    expect(path.contains('Apollo'), isTrue);
  });
}
