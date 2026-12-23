import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/remote_desktop_service.dart';
import 'package:path/path.dart' as p;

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

  test('remote config keeps audio device routing untouched', () {
    final raw = RemoteDesktopService.buildSunshineConfig('原传-PC');
    final lines = raw.split('\n').where((l) => l.trim().isNotEmpty).toList();
    expect(lines, isNotEmpty);
    expect(raw.toLowerCase(), isNot(contains('audio_')));
    expect(raw.toLowerCase(), isNot(contains('sound')));
  });

  test('CI Windows chain builds headless Apollo and verifies packaged SHA256',
      () async {
    final yaml = (await File('.github/workflows/build.yml').readAsString())
        .replaceAll('\r\n', '\n');

    final apolloStart = yaml.indexOf('  apollo-headless:\n');
    final windowsStart = yaml.indexOf('  windows:\n');
    final releaseStart = yaml.indexOf('  release:\n');
    expect(apolloStart, isNonNegative);
    expect(windowsStart, greaterThan(apolloStart));
    expect(releaseStart, greaterThan(windowsStart));

    final apolloJob = yaml.substring(apolloStart, windowsStart);
    expect(apolloJob, contains('runs-on: windows-latest'));
    expect(apolloJob, contains('timeout-minutes:'));
    expect(apolloJob, contains('msys2/setup-msys2@v2'));
    expect(apolloJob, contains('msystem: UCRT64'));
    expect(apolloJob, contains('ClassicOldSong/Apollo.git'));
    expect(apolloJob, contains('v0.4.6'));
    expect(apolloJob, contains('shell: msys2 {0}'));
    expect(
      apolloJob,
      contains(
        'bash third_party/apollo/cursor_patch/build-windows-runtime.sh '
        '_apollo_source _apollo_candidate',
      ),
    );
    expect(apolloJob, contains('SUNSHINE_TRAY 0'));
    expect(apolloJob, contains('-DSUNSHINE_TRAY=0'));
    expect(apolloJob, contains('sunshine.exe.sha256'));
    expect(apolloJob, contains('portable-archives.sha256'));
    expect(apolloJob, isNot(contains('sunshine.exe SHA256 与构建记录不一致')));
    expect(apolloJob, contains('System tray created'));
    expect(apolloJob, contains('yuan-cursor-v1'));
    expect(apolloJob, contains('actions/upload-artifact@v4'));
    expect(apolloJob, contains('apollo-headless-windows-x64'));

    final windowsJob = yaml.substring(windowsStart, releaseStart);
    expect(
      RegExp(r'needs:\s*\[test,\s*apollo-headless\]').hasMatch(windowsJob),
      isTrue,
    );
    expect(windowsJob, contains('actions/download-artifact@v4'));
    expect(windowsJob, contains('apollo-headless-windows-x64'));
    // 正式链绝不悄悄回退仓库内旧 zip。
    expect(windowsJob, isNot(contains('apollo-cursor-runtime-6c7aa3c.zip')));

    final buildStepStart =
        windowsJob.indexOf('- name: flutter build windows --release');
    final verifyStepStart = windowsJob.indexOf('- name: 校验内置远控文件');
    expect(buildStepStart, isNonNegative);
    expect(verifyStepStart, greaterThan(buildStepStart));
    final buildStep =
        windowsJob.substring(buildStepStart, verifyStepStart);
    expect(buildStep, contains('APOLLO_RUNTIME_DIR'));
    expect(
      buildStep,
      contains(r'APOLLO_RUNTIME_DIR: ${{ github.workspace }}/_apollo_runtime'),
    );
    expect(buildStep, contains('run: flutter build windows --release'));

    final verifyStep = windowsJob.substring(verifyStepStart);
    expect(verifyStep, contains('"sunshine.exe","zlib1.dll","assets/desktop.png"'));
    expect(verifyStep, contains('libsodium.dll'));
    expect(verifyStep, contains('Get-FileHash'));
    expect(verifyStep, contains('sunshine.exe.sha256'));
    expect(verifyStep, contains(r'$bundled -ne $expected'));
    expect(verifyStep, contains('System tray created'));
  });

  test('CMakeLists uses APOLLO_RUNTIME_DIR for remote with clean staging',
      () async {
    final cmake = (await File('windows/CMakeLists.txt').readAsString())
        .replaceAll('\r\n', '\n');
    final start = cmake.indexOf('set(APOLLO_STAGED');
    final end = cmake.indexOf('# 托盘图标随程序一起放到 exe 同目录。');
    expect(start, isNonNegative);
    expect(end, greaterThan(start));
    final section = cmake.substring(start, end);

    final envIdx = section.indexOf('ENV{APOLLO_RUNTIME_DIR}');
    final archiveIdx = section.indexOf('apollo-cursor-runtime-6c7aa3c.zip');
    expect(envIdx, isNonNegative);
    expect(archiveIdx, greaterThan(envIdx));

    final elseIdx = section.indexOf('else()', envIdx);
    expect(elseIdx, greaterThan(envIdx));
    final envBranch = section.substring(envIdx, elseIdx);
    // 显式传入 APOLLO_RUNTIME_DIR 时绝不碰旧 zip，缺文件必须 FATAL_ERROR。
    expect(envBranch, isNot(contains('APOLLO_ARCHIVE')));
    expect(envBranch, contains('zlib1.dll'));
    expect(envBranch, contains('assets/desktop.png'));
    expect(envBranch, contains('message(FATAL_ERROR'));

    expect(section, contains(r'file(REMOVE_RECURSE "${APOLLO_STAGED}")'));
    expect(
      section,
      contains(r'file(REMOVE_RECURSE \"${CMAKE_INSTALL_PREFIX}/remote\")'),
    );
    expect(section, contains(r'install(DIRECTORY "${APOLLO_STAGED}/"'));
    expect(section, contains(r'DESTINATION "${CMAKE_INSTALL_PREFIX}/remote"'));
    // 未设置环境变量时的本地开发回退分支保留原 zip 校验。
    expect(
      section,
      contains('90b8db0be71c0c637d87bf79d00e677d76d35050516ac83bda63fe9e498fcc4f'),
    );
  });

  test('computeRuntimeStamp tracks file bytes rather than size or mtime',
      () async {
    final root =
        await Directory.systemTemp.createTemp('yc-apollo-stamp-test-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final srcA = Directory(p.join(root.path, 'a'));
    final srcB = Directory(p.join(root.path, 'b'));
    for (final dir in [srcA, srcB]) {
      await Directory(p.join(dir.path, 'assets')).create(recursive: true);
      await File(p.join(dir.path, 'sunshine.exe'))
          .writeAsString('yuan-cursor-v1-payload-AAAA');
      await File(p.join(dir.path, 'zlib1.dll')).writeAsString('zlib-bytes-1111');
      await File(p.join(dir.path, 'assets', 'desktop.png'))
          .writeAsString('desktop-png');
    }

    final stampA1 = await RemoteDesktopService.computeRuntimeStamp(srcA);
    final stampB1 = await RemoteDesktopService.computeRuntimeStamp(srcB);
    expect(stampA1, stampB1);

    // 非运行时文件不参与指纹。
    await File(p.join(srcA.path, 'README-extra.txt')).writeAsString('notes');
    expect(await RemoteDesktopService.computeRuntimeStamp(srcA), stampA1);

    // 改 sunshine.exe 字节但保持长度与 mtime 不变，stamp 必须变化。
    final exeA = File(p.join(srcA.path, 'sunshine.exe'));
    final mtime = (await exeA.stat()).modified;
    await exeA.writeAsString('yuan-cursor-v1-payload-BBBB');
    await exeA.setLastModified(mtime);
    final stampA2 = await RemoteDesktopService.computeRuntimeStamp(srcA);
    expect(stampA2, isNot(stampA1));

    // 改 DLL 字节也会改变 stamp。
    final dllA = File(p.join(srcA.path, 'zlib1.dll'));
    await dllA.writeAsString('zlib-bytes-2222');
    final stampA3 = await RemoteDesktopService.computeRuntimeStamp(srcA);
    expect(stampA3, isNot(stampA2));
  });

  test('syncRuntimeCache refreshes stale cached sunshine.exe and stamp',
      () async {
    final root =
        await Directory.systemTemp.createTemp('yc-apollo-sync-test-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final src = Directory(p.join(root.path, 'src'));
    final dst = Directory(p.join(root.path, 'dst'));
    await Directory(p.join(src.path, 'assets')).create(recursive: true);
    await File(p.join(src.path, 'sunshine.exe'))
        .writeAsString('sunshine-binary-yuan-cursor-v1-v1');
    await File(p.join(src.path, 'zlib1.dll')).writeAsString('dll-v1');
    await File(p.join(src.path, 'assets', 'desktop.png'))
        .writeAsString('desktop-v1');

    // 预置带旧 stamp 的旧二进制缓存，模拟从旧版覆盖升级。
    await Directory(p.join(dst.path, 'assets')).create(recursive: true);
    await File(p.join(dst.path, 'sunshine.exe')).writeAsString('old-exe');
    await File(p.join(dst.path, 'zlib1.dll')).writeAsString('old-dll');
    await File(p.join(dst.path, 'assets', 'desktop.png'))
        .writeAsString('old-png');
    await File(p.join(dst.path, '.runtime_stamp'))
        .writeAsString('0.28.1:12345:67890:111');

    await RemoteDesktopService.syncRuntimeCache(src, dst);
    final stamp1 = await File(p.join(dst.path, '.runtime_stamp')).readAsString();
    expect(
      await File(p.join(dst.path, 'sunshine.exe')).readAsString(),
      'sunshine-binary-yuan-cursor-v1-v1',
    );
    expect(stamp1, await RemoteDesktopService.computeRuntimeStamp(src));

    // 已是最新时短路，不重写目标 exe。
    final targetExe = File(p.join(dst.path, 'sunshine.exe'));
    final sentinel = DateTime(2024, 1, 2, 3, 4, 5);
    await targetExe.setLastModified(sentinel);
    await RemoteDesktopService.syncRuntimeCache(src, dst);
    expect((await targetExe.stat()).modified.millisecondsSinceEpoch,
        sentinel.millisecondsSinceEpoch);

    // 打包源换成同长度的新字节：目标缓存必须刷新到新二进制。
    final srcExe = File(p.join(src.path, 'sunshine.exe'));
    await srcExe.writeAsString('sunshine-binary-yuan-cursor-v1-v2');
    await RemoteDesktopService.syncRuntimeCache(src, dst);
    expect(await targetExe.readAsString(), 'sunshine-binary-yuan-cursor-v1-v2');
    final stamp2 =
        await File(p.join(dst.path, '.runtime_stamp')).readAsString();
    expect(stamp2, isNot(stamp1));

    // stamp 还在但目标 exe 丢了补丁标记或被换掉，也会自愈重拷。
    await targetExe.writeAsString('tampered-without-patch-marker');
    await RemoteDesktopService.syncRuntimeCache(src, dst);
    expect(await targetExe.readAsString(), 'sunshine-binary-yuan-cursor-v1-v2');

    final leftovers = await dst
        .list(recursive: true)
        .where((e) => e.path.contains('.yc-tmp-') || e.path.contains('.yc-bak-'))
        .toList();
    expect(leftovers, isEmpty);
  });

  test('runCredsSetup kills process on timeout and cleans tracking', () async {
    if (!Platform.isWindows) return;
    final service = RemoteDesktopService.instance;
    addTearDown(service.stop);
    expect(service.hasCredsProcess, isFalse);

    await expectLater(
      service.runCredsSetup(
        'cmd.exe',
        ['/c', 'ping -n 30 127.0.0.1 >nul'],
        workingDirectory: Directory.systemTemp.path,
        timeout: const Duration(milliseconds: 800),
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(service.hasCredsProcess, isFalse);
  });

  test('stop() cancels an in-flight runCredsSetup child process', () async {
    if (!Platform.isWindows) return;
    final service = RemoteDesktopService.instance;
    addTearDown(service.stop);
    final future = service.runCredsSetup(
      'cmd.exe',
      ['/c', 'ping -n 30 127.0.0.1 >nul'],
      workingDirectory: Directory.systemTemp.path,
      timeout: const Duration(seconds: 20),
    );
    // future 内部的 try/catch 接管取消，这里只观察完成与字段清理。
    final resultFuture = future.then<Object?>((r) => r, onError: (Object e) => e);
    for (var i = 0; i < 100 && !service.hasCredsProcess; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(service.hasCredsProcess, isTrue);
    service.stop();
    await resultFuture.timeout(const Duration(seconds: 8));
    expect(service.hasCredsProcess, isFalse);
  });
}
