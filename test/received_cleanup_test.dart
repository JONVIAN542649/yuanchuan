// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:local_file_drop/pages/cache_content_page.dart';
import 'package:local_file_drop/services/app_state.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/platform_gateway.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/received_cleanup.dart';
import 'package:local_file_drop/models/chat_models.dart';
import 'package:local_file_drop/models/transfer_models.dart';
import 'package:path/path.dart' as p;

class _Inbox extends Fake implements PlatformGateway {
  _Inbox(this.root);
  final Directory root;
  @override
  Future<Directory> receiveDirectory() async => root;
}

class _Manager extends Fake implements TransferManager {
  @override
  final List<TransferRecord> records = [];
}

class _Store extends Fake implements ChatStore {
  @override
  final _Manager transferManager = _Manager();
  @override
  final List<ChatMessage> allMessages = [];
  @override
  List<ChatMessage> messagesOf(String id) => allMessages;
}

class _State extends Fake implements AppState {
  _State(Directory root) : gateway = _Inbox(root);
  @override
  final PlatformGateway gateway;
  @override
  final _Store chatStore = _Store();
}

// Windows runners may expose TEMP via an 8.3 alias. Use the physical
// directory for fixtures so the production path guard stays strict.
Directory _fixtureDirectory(String prefix) =>
    Directory(Directory.systemTemp.resolveSymbolicLinksSync())
        .createTempSync(prefix);

void main() {
  testWidgets('清理页面默认不选，取消不删，确认只删勾选的两份收件', (tester) async {
    final dir = _fixtureDirectory('yc_ui_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final app = _State(dir);
    final now = DateTime.now();
    for (final name in ['a.txt', 'b.txt', 'keep.txt', 'original.txt']) {
      final file = File(p.join(dir.path, name))..writeAsStringSync('abc');
      final sent = name == 'original.txt';
      app.chatStore.allMessages.add(ChatMessage(
          id: name,
          deviceId: 'a',
          direction: sent ? ChatDirection.send : ChatDirection.receive,
          kind: ChatKind.file,
          timestamp: now,
          status: sent ? ChatStatus.sent : ChatStatus.received,
          fileName: name,
          filePath: file.path,
          size: 3));
      if (!sent) {
        app.chatStore.transferManager.records.add(TransferRecord(
            id: name,
            deviceId: 'a',
            deviceName: 'a',
            name: name,
            relativePath: name,
            size: 3,
            direction: TransferDirection.receiving,
            status: TransferStatus.completed,
            createdAt: now,
            updatedAt: now,
            sha256: sha256.convert([97, 98, 99]).toString(),
            savePath: file.path));
      }
    }
    await tester.pumpWidget(
        MaterialApp(home: CacheContentPage(appState: app, deviceId: 'a')));
    await tester.pumpAndSettle();
    expect(find.text('original.txt'), findsNothing);
    expect(find.text('删除 (0)'), findsOneWidget);
    for (final name in ['a.txt', 'b.txt']) {
      await tester.tap(find.descendant(
          of: find.widgetWithText(ListTile, name),
          matching: find.byType(Checkbox)));
      await tester.pumpAndSettle();
    }
    for (final action in ['取消', '确认删除']) {
      await tester.tap(find.text('删除 (2)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      if (action == '取消') expect(dir.listSync(), hasLength(4));
    }
    for (var attempt = 0;
        attempt < 50 && dir.listSync().length > 2;
        attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(dir.listSync().map((e) => p.basename(e.path)),
        unorderedEquals(['keep.txt', 'original.txt']));
  });

  test('只删除核验通过的收件，拒绝发送、转发、替换、越界及缺失历史', () async {
    final tmp = _fixtureDirectory('yc_guard_');
    addTearDown(() => tmp.delete(recursive: true));
    final root = Directory(p.join(tmp.path, 'inbox'))..createSync();
    final file = File(p.join(root.path, 'test'))..writeAsStringSync('abc');
    final now = DateTime.now();
    ChatMessage msg(ChatDirection d) => ChatMessage(
        id: 'test',
        deviceId: 'a',
        direction: d,
        kind: ChatKind.file,
        timestamp: now,
        status: ChatStatus.received,
        filePath: file.path,
        size: 3);
    final m = msg(ChatDirection.receive);
    final sent = msg(ChatDirection.send);
    final refs = [m];
    final records = <TransferRecord>[];
    final guard = ReceivedCleanup(root, () => refs, () => records);
    expect(await guard.remove(m), false);
    records.add(TransferRecord(
        id: 'test',
        deviceId: 'a',
        deviceName: 'a',
        name: 'test',
        relativePath: 'test',
        size: 3,
        direction: TransferDirection.receiving,
        status: TransferStatus.completed,
        createdAt: now,
        updatedAt: now,
        sha256: sha256.convert([97, 98, 99]).toString(),
        savePath: file.path));
    expect(await guard.remove(sent), false);
    refs.add(sent);
    expect(await guard.remove(m), false);
    refs.remove(sent);
    expect(
        await ReceivedCleanup(
                Directory(p.join(tmp.path, 'other')), () => refs, () => records)
            .remove(m),
        false);
    file.writeAsStringSync('xyz');
    expect(await guard.remove(m), false);
    expect(file.readAsStringSync(), 'xyz');
    file.writeAsStringSync('abc');
    expect(await guard.remove(m), true);
    expect(file.existsSync(), false);
  });
}
