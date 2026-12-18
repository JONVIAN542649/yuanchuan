import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/transfer_models.dart';
import 'package:local_file_drop/pages/desktop_shell.dart';
import 'package:local_file_drop/pages/media_util.dart';
import 'package:local_file_drop/pages/mobile_library.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final desktop in [false, true]) {
    testWidgets('${desktop ? "电脑" : "手机"}收藏夹可见补建条目，文件未到时标记待同步', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final app = AppState();
      final identity = await DeviceIdentity.generate('test');
      app.identityService.identity = identity;
      final tm = TransferManager(
          identity: identity,
          gateway: app.gateway,
          deviceStore: app.deviceStore,
          endpointFor: (_) => null,
          authorize: (_) async => false);
      final store = ChatStore(transferManager: tm);
      app.attachTestStores(transferManager: tm, chatStore: store);
      await store.load();
      addTearDown(app.dispose);
      const rev = '000000000000000001:peer';
      store.mergeFavorites('peer', {
        'folders': {
          '资料': [rev, 0]
        },
        'notes': {
          'testfile': [rev, '测试附件', '资料']
        },
        'items': {
          'testfile': ['file', 'test.bin', 5, 1700000000000]
        },
      });
      await store.flush();
      await tester.pumpWidget(MaterialApp(
          home:
              desktop ? DesktopShell(appState: app) : MobileFavorites(store)));
      await tester.pumpAndSettle();
      if (desktop) {
        await tester.tap(find.byTooltip('收藏夹'));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('资料').first);
      await tester.pumpAndSettle();
      expect(find.text('测试附件'), findsOneWidget);
      expect(find.textContaining('待同步'), findsOneWidget);
      if (!desktop) {
        expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNull);
      }
      // 无发现地址、无网络。只用临时文件验证接收后的打开入口。
      final dir = Directory.systemTemp.createTempSync('favorite_widget_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/test.bin')..writeAsStringSync('hello');
      final now = DateTime.now();
      await store.attachFavorite(
          'peer',
          'testfile',
          TransferRecord(
              id: 'testbody',
              deviceId: 'peer',
              deviceName: 'test',
              name: 'test.bin',
              relativePath: 'test.bin',
              size: 5,
              direction: TransferDirection.receiving,
              status: TransferStatus.completed,
              createdAt: now,
              updatedAt: now,
              savePath: file.path));
      await tester.pumpAndSettle();
      expect(find.textContaining('待同步'), findsNothing);
      expect(canOpenMessage(store.notedMessages.single), isTrue);
      if (!desktop) {
        expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNotNull);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
}
