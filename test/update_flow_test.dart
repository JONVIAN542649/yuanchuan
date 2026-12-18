import 'dart:async';
import 'dart:io';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/pages/update_page.dart';
import 'package:local_file_drop/services/update_service.dart';

const release = ReleaseInfo(
  version: '99.0.0',
  notes: 'Test update',
  pageUrl: 'https://example.com/release',
  assetUrl: 'https://example.com/release.apk',
  assetName: 'release.apk',
);

void main() {
  testWidgets('desktop indicator only calls update when clicked', (
    tester,
  ) async {
    var clicks = 0;
    Future<void> render(ReleaseInfo? available) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DesktopUpdateButton(
            release: available,
            onPressed: () => clicks++,
          ),
        ),
      ),
    );
    await render(null);
    expect(find.text('更新可用'), findsNothing);
    await render(release);
    await tester.pumpAndSettle();
    expect(find.text('更新可用'), findsOneWidget);
    expect(clicks, 0);
    await tester.tap(find.text('更新可用'));
    expect(clicks, 1);
  });

  testWidgets('Android background download closes dialog, never installs', (
    tester,
  ) async {
    final download = Completer<String>();
    var calls = 0;
    var installs = 0;
    final transfer = UpdateTransfer(
      download: (_, {onProgress}) {
        calls++;
        return download.future;
      },
    );
    addTearDown(transfer.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return Scaffold(
              body: TextButton(
                onPressed: () async {
                  await showDialog<bool>(
                    context: context,
                    builder: (_) => UpdateDialog(
                      release: release,
                      isAndroid: true,
                      transfer: transfer,
                      beforeInstall: () async {
                        installs++;
                      },
                    ),
                  );
                },
                child: const Text('open'),
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(find.text('稍后'), findsNothing);
    await tester.tap(find.text('后台下载'));
    await tester.pumpAndSettle();
    expect(find.byType(UpdateDialog), findsNothing);
    expect(transfer.downloading, isTrue);
    expect(await transfer.fetch(release), isNull);
    expect(calls, 1);
    download.complete('test.apk');
    await tester.pumpAndSettle();
    expect(transfer.path, 'test.apk');
    expect(installs, 0);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('立即安装'), findsOneWidget);
  });

  test('retry and reuse a completed download', () async {
    final dir = Directory.systemTemp.createTempSync('yc_update_flow_test_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final apk = File('${dir.path}/release.apk')..writeAsStringSync('dummy');
    var calls = 0;
    final transfer = UpdateTransfer(
      download: (_, {onProgress}) async {
        if (++calls == 1) throw StateError('network error');
        return apk.path;
      },
    );
    addTearDown(transfer.dispose);
    expect(await transfer.fetch(release), isNull);
    expect(transfer.error, contains('network error'));
    expect(await transfer.fetch(release), apk.path);
    expect(await transfer.fetch(release), apk.path);
    expect(calls, 2);
    apk.deleteSync();
    expect(await transfer.fetch(release), apk.path);
    expect(calls, 3);
  });
}
