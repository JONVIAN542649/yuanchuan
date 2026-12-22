import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/remote_desktop_service.dart';

void main() {
  test(
    'Apollo config preserves DXGI and LAN settings without audio overrides',
    () {
      final lines =
          RemoteDesktopService.buildSunshineConfig('原传-PC').split('\n');
      expect(
        lines,
        unorderedEquals([
          'origin_web_ui_allowed = pc',
          'address_family = ipv4',
          'upnp = disabled',
          'hide_tray_controls = enabled',
          'notify_pre_releases = disabled',
          'capture = ddx',
          'qsv_preset = veryfast',
          'nvenc_preset = 1',
          'min_threads = 2',
          'lan_encryption_mode = 1',
          'file_state = yuan_state.json',
          'sunshine_name = 原传-PC',
        ]),
      );
    },
  );

  test('only the pinned tray class belonging to the child is eligible', () {
    const matches = RemoteDesktopService.isApolloTray;
    expect(matches(42, 42, 'TRAY'), isTrue);
    expect(matches(42, 42, 'tray'), isTrue);
    expect(matches(42, 43, 'TRAY'), isFalse);
    expect(matches(0, 0, 'TRAY'), isFalse);
    expect(matches(42, 42, 'Shell_TrayWnd'), isFalse);
    expect(matches(42, 42, 'DXGI'), isFalse);
  });

  testWidgets('stop cancels both polling phases and clears the session', (
    tester,
  ) async {
    final service = RemoteDesktopService.instance;
    addTearDown(service.stop);
    var calls = 0;
    service.startTraySweep(() => calls++);
    expect(calls, 1);
    await tester.pump(const Duration(milliseconds: 50));
    expect(calls, 2);
    service.stop();
    await tester.pump(const Duration(seconds: 10));
    expect(calls, 2);

    service.allowedDevice = 'phone';
    service.startTraySweep(() => calls++);
    await tester.pump(const Duration(seconds: 5));
    final startupCalls = calls;
    await tester.pump(const Duration(seconds: 3));
    expect(calls, startupCalls + 1);
    expect(service.traySweepActive, isTrue);
    service.stop();
    service.stop();
    expect(service.traySweepActive, isFalse);
    expect(service.allowedDevice, isNull);
    expect(service.running, isFalse);
    await tester.pump(const Duration(seconds: 10));
    expect(calls, startupCalls + 1);
  });

  test('working tree has no audio or sound file changes', () {
    final status = Process.runSync('git', [
      'status',
      '--porcelain',
      '--untracked-files=all',
    ]);
    expect(status.exitCode, 0, reason: status.stderr.toString());
    expect(
      status.stdout,
      isNot(
        matches(
          RegExp(
            r'audio|sound|\.(wav|mp3|ogg|flac|aac|m4a)$',
            caseSensitive: false,
            multiLine: true,
          ),
        ),
      ),
    );
  }, skip: FileSystemEntity.typeSync('.git') == FileSystemEntityType.notFound);
}
