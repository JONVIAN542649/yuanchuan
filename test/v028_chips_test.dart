// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/pages/ai_assistant_page.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/schedule_store.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:local_file_drop/theme/app_motion.dart';
import 'package:local_file_drop/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:local_file_drop/models/any_quick_reply.dart';
import 'package:local_file_drop/services/any_session_store.dart';

const data = '''{"prompt":"选择时间","options":[
 {"id":"a","label":"早上","value":"明早八点","kind":"time"},
 {"id":"b","label":"下午","value":"下午三点","kind":"confirm"},
 {"id":"c","label":"自己填","allowCustomInput":true}]}''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  test('fences and tags are stripped, invalid metadata stays hidden', () {
    for (final s in [
      '```quick_replies\n$data\n```',
      '<quick_replies>$data</quick_replies>'
    ]) {
      final parsed = parseQuickReplies('正文\n$s');
      expect(parsed.cleanText, '正文');
      expect(parsed.block!.options.first.value, '明早八点');
      expect(parsed.block!.options.last.allowCustomInput, isTrue);
    }
    for (final s in [
      '<quick_replies>bad</quick_replies>',
      '```quick_replies\n{',
      '<quick_replies>{"options":[null,{}]}</quick_replies>'
    ]) {
      expect(parseQuickReplies('正文$s'), (cleanText: '正文', block: null));
    }
    expect(parseQuickReplies('普通文本').cleanText, '普通文本');
  });
  for (final desktop in [true, false]) {
    for (final multi in [true, false]) {
      testWidgets('PC=$desktop multi=$multi inline options and history locks',
          (tester) async {
        tester.view.physicalSize = Size(desktop ? 1200 : 400, 850);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final app = await _createAppState();
        addTearDown(app.dispose);
        const id = AnySessionStore.assistantId;
        final json = data.replaceFirst('{', '{"multiSelect":$multi,');
        await app.anySessions.appendMessage(
            id,
            AnyChatMessage(
                id: 'old',
                role: 'assistant',
                timestamp: DateTime.now(),
                content:
                    '旧消息<quick_replies>${data.replaceFirst('早上', '旧选项').replaceFirst('下午', '旧下午').replaceFirst('自己填', '旧手输')}</quick_replies>'));
        final parsed =
            parseQuickReplies('现在\n<quick_replies>$json</quick_replies>');
        await app.anySessions.appendMessage(
            id,
            AnyChatMessage(
                id: 'new',
                role: 'assistant',
                timestamp: DateTime.now(),
                content: parsed.cleanText,
                attachments: [
                  {'quick_replies': parsed.block!.toJson()}
                ]));
        await tester.pumpWidget(MaterialApp(
            theme: buildAppTheme(Brightness.dark),
            home: AiAssistantPage(appState: app, desktopLayout: desktop)));
        await tester.pump();
        await tester.pump(kMotionDuration ~/ 2);
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();
        if (!desktop) expect(find.byTooltip('访问权限'), findsNothing);
        expect(find.textContaining('quick_replies'), findsNothing);
        bool enabled(String label) =>
            tester
                .widget<OutlinedButton>(find.ancestor(
                    of: find.text(label),
                    matching: find.byType(OutlinedButton)))
                .onPressed !=
            null;
        expect(enabled('旧选项'), isFalse);
        expect(enabled('早上'), isTrue);
        await tester.tap(find.text('自己填').last);
        await tester.pumpAndSettle();
        final field = find.byType(EditableText).last;
        expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
        await tester.enterText(field, '自由草稿');
        await tester.tap(find.text('早上'));
        await tester.pumpAndSettle();
        if (multi) {
          expect(app.anySessions.sessionById(id)!.messages.length, 2);
          await tester.tap(find.text('下午').last);
          await tester.pumpAndSettle();
          await tester.tap(find.text('发送所选').first);
          await tester.pumpAndSettle();
        } else {
          // 两段式（v0.28.4 规格）：单选点选也只选中，必须点「发送所选」才发送。
          await tester.tap(find.text('发送所选').first);
          await tester.pumpAndSettle();
        }
        expect(
            app.anySessions
                .sessionById(id)!
                .messages
                .where((m) => m.role == 'user')
                .single
                .content,
            multi ? '明早八点、下午三点' : '明早八点');
        expect(enabled('早上'), isFalse);
        expect(tester.widget<EditableText>(field).controller.text, '自由草稿');
        expect(tester.takeException(), isNull);
      });
    }
  }
}

Future<AppState> _createAppState({bool workMode = false}) async {
  final app = AppState();
  final identity = await DeviceIdentity.generate('测试电脑');
  app.identityService.identity = identity;
  final scheduleStore = ScheduleStore(localDeviceId: identity.id);
  await scheduleStore.load();
  await app.pluginRegistry.load();
  await app.anyConfig.load();
  await app.anyConfig.setWorkMode(workMode);
  await app.anySessions.load();
  await app.draftStore.load();
  final manager = TransferManager(
    identity: identity,
    gateway: app.gateway,
    deviceStore: app.deviceStore,
    endpointFor: (_) => null,
    authorize: (_) async => false,
    readSchedule: (_) => scheduleStore.payload(),
    applySchedule: (peer, data) => scheduleStore.merge(peer, data),
  );
  final chatStore = ChatStore(transferManager: manager);
  await chatStore.load();
  app.attachTestStores(
    transferManager: manager,
    chatStore: chatStore,
    scheduleStore: scheduleStore,
  );
  return app;
}
