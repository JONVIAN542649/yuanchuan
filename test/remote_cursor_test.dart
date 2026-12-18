import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/remote_cursor.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late File marker;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('yc_cursor_test');
    marker = File(p.join(tmp.path, '.cursor_active'));
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('RemoteCursor never replaces the Windows system cursor', () {
    final code = File('lib/services/remote_cursor.dart')
        .readAsLinesSync()
        .where((line) => !line.trimLeft().startsWith('//'))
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

  test('startup check only reads the marker and never reloads cursors', () {
    marker.writeAsStringSync('1');
    var calls = 0;
    final cleanup = RemoteCursorCleanup(
      marker: marker,
      isWindows: true,
      setCursors: () {
        calls++;
        return 1;
      },
    );

    expect(cleanup.hasLegacyMarker, isTrue);
    expect(cleanup.hasLegacyMarker, isTrue);
    expect(calls, 0, reason: '只读检查不能调用 SPI_SETCURSORS');
    expect(marker.existsSync(), isTrue);
  });

  test('restore runs once, then clears the marker so repeats are no-ops', () {
    marker.writeAsStringSync('1');
    var calls = 0;
    final cleanup = RemoteCursorCleanup(
      marker: marker,
      isWindows: true,
      setCursors: () {
        calls++;
        return 1;
      },
    );

    expect(cleanup.restoreSystemCursors(), isTrue);
    expect(calls, 1);
    expect(marker.existsSync(), isFalse);
    expect(cleanup.hasLegacyMarker, isFalse);

    expect(cleanup.restoreSystemCursors(), isFalse);
    expect(calls, 1, reason: '标记已清除后重复执行不能再重置系统指针');
  });

  test('failed restore keeps the marker so the user can retry', () {
    marker.writeAsStringSync('1');
    var calls = 0;
    var succeed = false;
    final cleanup = RemoteCursorCleanup(
      marker: marker,
      isWindows: true,
      setCursors: () {
        calls++;
        return succeed ? 1 : 0;
      },
    );

    expect(cleanup.restoreSystemCursors(), isFalse);
    expect(calls, 1);
    expect(marker.existsSync(), isTrue, reason: '恢复失败不得清除标记');

    succeed = true;
    expect(cleanup.restoreSystemCursors(), isTrue);
    expect(calls, 2);
    expect(marker.existsSync(), isFalse);
  });

  test('no marker: a large or custom system cursor is left untouched', () {
    var calls = 0;
    final cleanup = RemoteCursorCleanup(
      marker: marker,
      isWindows: true,
      setCursors: () {
        calls++;
        return 1;
      },
    );

    expect(marker.existsSync(), isFalse);
    expect(cleanup.hasLegacyMarker, isFalse);
    expect(cleanup.restoreSystemCursors(), isFalse);
    expect(calls, 0);
  });

  test('non-Windows: cleanup is a no-op even if a marker exists', () {
    marker.writeAsStringSync('1');
    var calls = 0;
    final cleanup = RemoteCursorCleanup(
      marker: marker,
      isWindows: false,
      setCursors: () {
        calls++;
        return 1;
      },
    );

    expect(cleanup.hasLegacyMarker, isFalse);
    expect(cleanup.restoreSystemCursors(), isFalse);
    expect(calls, 0);
    expect(marker.existsSync(), isTrue);
  });

  test('service never auto-restores cursors on startup or stop', () {
    final service =
        File('lib/services/remote_desktop_service.dart').readAsStringSync();
    expect(service.contains('restoreIfNeeded'), isFalse);
    expect(service.contains('RemoteCursor.enable'), isFalse);
    expect('RemoteCursor.restoreSystemCursors()'.allMatches(service).length, 1);
    expect('RemoteCursor.hasLegacyMarker()'.allMatches(service).length, 2);
  });

  test('legacy marker path stays in the Apollo state directory', () {
    final path = RemoteCursor.markerFile().path;
    expect(path.endsWith('.cursor_active'), isTrue);
    expect(path.contains('Apollo'), isTrue);
  });
}
