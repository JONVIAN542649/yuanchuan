import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/pages/vault_page.dart';
import 'package:local_file_drop/vault/sodium_ffi.dart';
import 'package:local_file_drop/vault/vault_controller.dart';
import 'package:local_file_drop/vault/vault_platform.dart';
import 'package:local_file_drop/vault/windows_dpapi.dart';

void main() {
  late SodiumFfi sodium;

  setUpAll(() {
    sodium = SodiumFfi.open();
  });

  testWidgets('VaultPage onboarding, recovery verify, entry CRUD, lazy secret, lock',
      (tester) async {
    final tempDir = Directory.systemTemp.createTempSync('yc_vault_page_test_');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    final protector = TestLocalKeyProtector(sodium, sodium.randomBytes(32));
    final platform = TestVaultPlatform();
    final ctrl = VaultController(
      sodium: sodium,
      rootDir: tempDir,
      protector: protector,
      platform: platform,
    );
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: VaultPage(controller: ctrl),
      ),
    );
    await tester.pumpAndSettle();

    expect(platform.captureProtected, isTrue);
    expect(find.text('创建本地密码保险箱'), findsOneWidget);

    const pwd = 'Correct-Horse-Battery-Staple-99!';
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), pwd);
    await tester.enterText(fields.at(1), pwd);
    await tester.pump();

    await tester.tap(find.text('创建保险箱'));
    await tester.pumpAndSettle();

    // Recovery key dialog appears with 24 BIP-39 words.
    expect(find.text('请立即抄写并保存恢复密钥'), findsOneWidget);
    final selectable = tester.widget<SelectableText>(find.byType(SelectableText));
    final words = (selectable.data ?? '').trim().split(RegExp(r'\s+'));
    expect(words.length, equals(24));

    await tester.tap(find.byType(CheckboxListTile));
    await tester.enterText(
      find.widgetWithText(TextField, '抄写验证：输入第 1 词和第 24 词（空格隔开）'),
      '${words.first} ${words.last}',
    );
    await tester.pump();
    await tester.tap(find.text('我已妥善保存'));
    await tester.pumpAndSettle();

    // Unlocked empty state.
    expect(find.text('还没有密码条目，点右上角“新建”添加'), findsOneWidget);

    // Add an entry.
    await tester.tap(find.text('新建'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, '标题 *'), 'Example');
    await tester.enterText(find.widgetWithText(TextField, '账号 / 用户名'), 'bob');
    await tester.enterText(find.widgetWithText(TextField, '密码 *'), 'my-vault-pw!');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    // Entry appears in list; password is masked until revealed.
    expect(find.text('Example'), findsWidgets);
    expect(find.text('••••••••••••••••'), findsOneWidget);
    expect(find.text('my-vault-pw!'), findsNothing);

    // Reveal password lazily.
    await tester.tap(find.byTooltip('显示'));
    await tester.pump();
    expect(find.text('my-vault-pw!'), findsOneWidget);

    // Lock vault manually.
    await tester.tap(find.byTooltip('锁定'));
    await tester.pumpAndSettle();
    expect(find.text('密码保险箱已锁定'), findsOneWidget);

    // Unlock again, then simulate background -> foreground lifecycle transition.
    await tester.enterText(
      find.widgetWithText(TextField, '主密码'),
      pwd,
    );
    await tester.tap(find.text('解锁'));
    await tester.pumpAndSettle();
    expect(ctrl.isUnlocked, isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(ctrl.isUnlocked, isFalse);
    expect(find.text('密码保险箱已锁定'), findsOneWidget);
  });
}
