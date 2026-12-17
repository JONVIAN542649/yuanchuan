import 'dart:convert';

import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/chat_models.dart';
import 'package:local_file_drop/pages/chat_page.dart';
import 'package:local_file_drop/pages/desktop_shell.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('marqueeEffectiveStartY adjusts start Y for reverse:true scroll delta',
      () {
    // Scrolling upward (toward older messages) increases scroll offset and
    // shifts previously rendered items downward in viewport coordinates.
    expect(marqueeEffectiveStartY(200, 100, 350), 450);
    // Scrolling back down decreases scroll offset and shifts items upward.
    expect(marqueeEffectiveStartY(400, 300, 120), 220);
  });

  testWidgets('ChatPage long-press enters multi-select, toggles, selects all, copies, and cancels',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final now = DateTime(2026, 12, 17, 20, 0);
    final messages = [
      ChatMessage(
        id: 'm1',
        deviceId: 'pc1',
        direction: ChatDirection.receive,
        kind: ChatKind.text,
        timestamp: now,
        status: ChatStatus.received,
        textContent: '第一条消息',
      ),
      ChatMessage(
        id: 'm2',
        deviceId: 'pc1',
        direction: ChatDirection.send,
        kind: ChatKind.text,
        timestamp: now.add(const Duration(seconds: 10)),
        status: ChatStatus.sent,
        textContent: '第二条消息',
      ),
    ];

    SharedPreferences.setMockInitialValues({
      'local_file_drop.chat.pc1':
          jsonEncode(messages.map((m) => m.toJson()).toList()),
    });

    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          final args = call.arguments as Map<dynamic, dynamic>;
          copiedText = args['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final appState = AppState();
    final identity = await DeviceIdentity.generate('test-phone');
    final tm = TransferManager(
      identity: identity,
      gateway: appState.gateway,
      deviceStore: appState.deviceStore,
      endpointFor: (_) => null,
      authorize: (_) async => false,
    );
    final chatStore = ChatStore(transferManager: tm);
    appState.attachTestStores(transferManager: tm, chatStore: chatStore);
    await chatStore.load();
    addTearDown(appState.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatPage(appState: appState, deviceId: 'pc1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Long-press first message to enter selection mode.
    await tester.longPress(find.text('第一条消息'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 条'), findsOneWidget);

    // Tap second message to add it.
    await tester.tap(find.text('第二条消息'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 条'), findsOneWidget);

    // Tap second message again to unselect it.
    await tester.tap(find.text('第二条消息'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 条'), findsOneWidget);

    // Tap 全选 to select all messages.
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 条'), findsOneWidget);
    expect(find.text('取消全选'), findsOneWidget);

    // Tap 复制 to copy selected messages and exit selection mode.
    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();
    expect(copiedText, '第一条消息\n第二条消息');
    expect(find.text('已选 2 条'), findsNothing);

    // Let the SnackBar dismiss before tapping the bottom selection bar again.
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    // Re-enter selection mode and cancel via close icon.
    await tester.longPress(find.text('第一条消息'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 条'), findsOneWidget);
    await tester.tap(find.byTooltip('取消选择'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 条'), findsNothing);
  });
}
