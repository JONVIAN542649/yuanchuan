import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/chat_models.dart';
import 'package:local_file_drop/models/transfer_models.dart';
import 'package:local_file_drop/services/chat_store.dart';
import 'package:local_file_drop/services/device_store.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/platform_gateway.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

Future<void> waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('等待聊天状态超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late DeviceIdentity senderIdentity;
  late DeviceIdentity receiverIdentity;
  late TransferManager sender;
  late TransferManager receiver;
  late ChatStore senderStore;
  late ChatStore receiverStore;
  late DiscoveredDevice endpoint;
  late bool online;

  setUp(() async {
    online = true;
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('local_file_drop_chat_test');
    senderIdentity = await DeviceIdentity.generate('chat-sender');
    receiverIdentity = await DeviceIdentity.generate('chat-receiver');
    final senderGateway = _ChatGateway(Directory(p.join(temp.path, 'sender')));
    final receiverGateway =
        _ChatGateway(Directory(p.join(temp.path, 'receiver')));
    receiver = TransferManager(
      identity: receiverIdentity,
      readFavorites: (id) => receiverStore.favoritesFor(id),
      favoriteMessage: (peer, id) => receiverStore.favoriteMessage(peer, id),
      attachFavorite: (peer, id, record) =>
          receiverStore.attachFavorite(peer, id, record),
      applyFavorites: (id, data) => receiverStore.mergeFavorites(id, data),
      gateway: receiverGateway,
      deviceStore: DeviceStore(),
      endpointFor: (_) => null,
      authorize: (hello) async =>
          hello.deviceId == senderIdentity.id &&
          base64Encode(hello.publicKey) == senderIdentity.publicKeyBase64,
    );
    await receiver.start(port: 0);
    endpoint = DiscoveredDevice(
      device: TrustedDevice(
        id: receiverIdentity.id,
        name: receiverIdentity.name,
        publicKey: receiverIdentity.publicKeyBase64,
      ),
      host: InternetAddress.loopbackIPv4.address,
      port: receiver.serverPort!,
      lastSeen: DateTime.now(),
    );
    sender = TransferManager(
      identity: senderIdentity,
      readFavorites: (id) => senderStore.favoritesFor(id),
      favoriteMessage: (peer, id) => senderStore.favoriteMessage(peer, id),
      attachFavorite: (peer, id, record) =>
          senderStore.attachFavorite(peer, id, record),
      applyFavorites: (id, data) => senderStore.mergeFavorites(id, data),
      gateway: senderGateway,
      deviceStore: DeviceStore(),
      endpointFor: (_) => online ? endpoint : null,
      authorize: (_) async => false,
    );
    await sender.start(port: 0);
    senderStore = ChatStore(transferManager: sender);
    await senderStore.load();
    receiverStore = ChatStore(transferManager: receiver);
    await receiverStore.load();
  });

  tearDown(() async {
    senderStore.dispose();
    receiverStore.dispose();
    await sender.close();
    await receiver.close();
    // Windows 下新文件可能被杀软短暂持句柄，删除带重试。
    for (var attempt = 0; attempt < 5; attempt++) {
      try {
        if (await temp.exists()) await temp.delete(recursive: true);
        return;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
  });

  test('收藏夹移动顺序会持久化，移到边界外不改变顺序', () async {
    for (final name in ['A', 'B', 'C']) {
      senderStore.createFolder(name);
    }
    senderStore.reorderFolder(0, 2);
    senderStore.reorderFolder(0, -1);
    senderStore.reorderFolder(2, 3);
    expect(senderStore.favoriteFolders, ['B', 'C', 'A']);
    await senderStore.flush();
    final restored = ChatStore(transferManager: sender);
    await restored.load();
    expect(restored.favoriteFolders, ['B', 'C', 'A']);
    restored.reorderFolder(2, 0);
    expect(restored.favoriteFolders, ['A', 'B', 'C']);
    await restored.flush();
    restored.dispose();
  });

  test('双端收藏合并、重命名、移除及离线旧版本不能复活收藏', () async {
    final a = senderIdentity.id, b = receiverIdentity.id;
    final m = await senderStore.sendText(endpoint, 'shared text');
    await waitUntil(
        () => receiverStore.messageById(m.id)?.status == ChatStatus.received);
    senderStore.createFolder('A');
    senderStore.createFolder('B');
    senderStore.reorderFolder(1, 0);
    senderStore.setNote(m.id, '标题');
    senderStore.moveToFolder(m.id, 'A');
    final first = senderStore.favoritesFor(b);
    expect(jsonEncode(first), isNot(contains('shared text')));
    expect(senderStore.favoritesFor('other')['notes'], isEmpty);
    receiverStore.mergeFavorites(a, first);
    expect(receiverStore.favoriteFolders, ['B', 'A']);
    expect(receiverStore.folderOf(m.id), 'A');
    expect(receiverStore.messageById(m.id)?.note, '标题');
    receiverStore.renameFolder('A', 'C');
    receiverStore.setNote(m.id, '手机编辑');
    senderStore.mergeFavorites(b, receiverStore.favoritesFor(a));
    expect(senderStore.folderOf(m.id), 'C');
    expect(senderStore.notedMessages.single.note, '手机编辑');
    senderStore.deleteFolder('C');
    receiverStore.mergeFavorites(a, senderStore.favoritesFor(b));
    expect(receiverStore.folderOf(m.id), isNull);
    receiverStore.setNote(m.id, null);
    senderStore.mergeFavorites(b, receiverStore.favoritesFor(a));
    expect(senderStore.notedMessages, isEmpty);
    receiverStore.mergeFavorites(a, first);
    expect(receiverStore.notedMessages, isEmpty);
    expect(receiverStore.favoriteFolders, ['B']);
    await senderStore.flush();
    await receiverStore.flush();
  });

  test('收藏仅通过已配对的加密局域网连接双向同步', () async {
    final ip = (await NetworkInterface.list(type: InternetAddressType.IPv4))
        .expand((i) => i.addresses)
        .where(isPrivateLan)
        .firstOrNull;
    if (ip == null) {
      markTestSkipped('无私网接口');
      return;
    }
    final id = receiverIdentity.id;
    endpoint = DiscoveredDevice(
        device: endpoint.device,
        host: ip.address,
        port: endpoint.port,
        lastSeen: DateTime.now());
    final m = await senderStore.sendText(endpoint, 'text');
    await waitUntil(
        () => receiverStore.messageById(m.id)?.status == ChatStatus.received);
    senderStore.setNote(m.id, '电脑');
    expect(await sender.syncFavorites(id), isFalse);
    await sender.deviceStore.addOrUpdate(endpoint.device);
    await receiver.deviceStore.addOrUpdate(TrustedDevice(
        id: senderIdentity.id,
        name: senderIdentity.name,
        publicKey: senderIdentity.publicKeyBase64));
    expect(await sender.syncFavorites(id), isTrue);
    expect(receiverStore.notedMessages.single.note, '电脑');
    receiverStore.setNote(m.id, '手机');
    expect(await sender.syncFavorites(id), isTrue);
    expect(senderStore.notedMessages.single.note, '手机');
    expect(await sender.syncFavorites(id), isTrue);
  });

  test('旧备注和目录映射可保留，空索引与其他设备不能覆盖同 ID 收藏', () async {
    final peer = receiverIdentity.id;
    const id = 'legacy_file';
    final legacy = ChatMessage(
      id: id,
      deviceId: peer,
      direction: ChatDirection.send,
      kind: ChatKind.file,
      timestamp: DateTime(2024),
      note: '原备注',
      fileName: 'legacy.txt',
      filePath: '/mock/local.txt',
      size: 12,
      status: ChatStatus.sent,
    );
    SharedPreferences.setMockInitialValues({
      'local_file_drop.chat.$peer': jsonEncode([legacy.toJson()]),
      'local_file_drop.fav.folders': <String>['旧收藏'],
      'local_file_drop.fav.map': jsonEncode({id: '旧收藏'}),
    });
    final store = ChatStore(transferManager: sender);
    await store.load();
    addTearDown(store.dispose);
    final page = store.favoritesFor(peer);
    expect(jsonEncode(page), isNot(contains('/mock/local.txt')));
    expect(store.favoritesFor('other')['items'], isEmpty);
    store.mergeFavorites(peer, {'folders': {}, 'notes': {}, 'items': {}});
    store.mergeFavorites('other', {
      ...page,
      'notes': {
        id: ['000000000000000005:other', '不同会话', '旧收藏']
      },
    });
    expect(store.favoriteMessage('other', id), isNull);
    expect(store.notedMessages.single.toJson(), legacy.toJson());
    expect(store.folderOf(id), '旧收藏');
    store.setNote(id, null);
    store.clearConversation(peer);
    store.mergeFavorites(peer, page);
    expect(store.notedMessages, isEmpty);
    await store.flush();
  });

  test('单配对设备可同步孤儿设备下的历史收藏，避免空文件夹', () async {
    final peer = receiverIdentity.id;
    await sender.deviceStore.addOrUpdate(endpoint.device);
    final orphan = ChatMessage(
      id: 'orphan_fav_1',
      deviceId: 'old-paired-device-id',
      direction: ChatDirection.send,
      kind: ChatKind.text,
      timestamp: DateTime(2026, 1, 1),
      note: '跨换机收藏',
      textContent: '重要文本',
      size: 12,
      status: ChatStatus.sent,
    );
    SharedPreferences.setMockInitialValues({
      'local_file_drop.chat.old-paired-device-id': jsonEncode([orphan.toJson()]),
      'local_file_drop.fav.folders': <String>['工作'],
      'local_file_drop.fav.map': jsonEncode({orphan.id: '工作'}),
    });
    final store = ChatStore(transferManager: sender);
    await store.load();
    addTearDown(store.dispose);

    final snapshot = store.favoritesFor(peer);
    expect((snapshot['items'] as Map).containsKey(orphan.id), isTrue);
    expect((snapshot['notes'] as Map).containsKey(orphan.id), isTrue);
    expect((snapshot['folders'] as Map).containsKey('工作'), isTrue);
    expect(store.favoriteMessage(peer, orphan.id)?.id, orphan.id);
    // 未配对的陌生 id 依然不可读取。
    expect(store.favoritesFor('unpaired-stranger')['items'], isEmpty);
    expect(store.favoriteMessage('unpaired-stranger', orphan.id), isNull);
  });

  test('收藏在会话缺失、文件丢失和断线后双向补齐且不会重复', () async {
    final ip = (await NetworkInterface.list(type: InternetAddressType.IPv4))
        .expand((i) => i.addresses)
        .where(isPrivateLan)
        .firstOrNull;
    if (ip == null) {
      markTestSkipped('无私网接口');
      return;
    }
    final a = senderIdentity.id, b = receiverIdentity.id;
    endpoint = DiscoveredDevice(
        device: endpoint.device,
        host: ip.address,
        port: endpoint.port,
        lastSeen: DateTime.now());
    await sender.deviceStore.addOrUpdate(endpoint.device);
    await receiver.deviceStore.addOrUpdate(TrustedDevice(
        id: a,
        name: senderIdentity.name,
        publicKey: senderIdentity.publicKeyBase64));
    final text = await senderStore.sendText(endpoint, '仅供测试的正文');
    final source = File(p.join(temp.path, 'sample.bin'));
    final bytes = List.generate(transferChunkSize + 17, (i) => i % 251);
    await source.writeAsBytes(bytes);
    final file = (await senderStore.sendFiles(endpoint, [
      TransferItem(
          id: randomId(),
          name: 'sample.bin',
          relativePath: 'sample.bin',
          size: bytes.length,
          path: source.path)
    ]))
        .single;
    await waitUntil(() => [text, file].every((m) =>
        senderStore.messageById(m.id)?.status == ChatStatus.sent &&
        receiverStore.messageById(m.id)?.status == ChatStatus.received));
    final original = File(receiverStore.messageById(file.id)!.filePath!);
    online = false;
    receiverStore.clearConversation(a);
    senderStore.createFolder('资料');
    for (final m in [text, file]) {
      senderStore.setNote(m.id, '测试');
      senderStore.moveToFolder(m.id, '资料');
    }
    expect(
        jsonEncode(senderStore.favoritesFor(b)), isNot(contains(source.path)));
    expect(await sender.syncFavorites(b), isFalse);
    expect(receiverStore.notedMessages, isEmpty);
    online = true;
    final parked = await source.rename('${source.path}.offline');
    expect(await sender.syncFavorites(b), isFalse);
    expect(receiverStore.favoriteFolders, ['资料']);
    expect(receiverStore.notedMessages, hasLength(2));
    expect(receiverStore.messageById(file.id)!.filePath, isNull);
    expect(receiverStore.messageById(file.id)!.status, ChatStatus.pending);
    expect(receiverStore.messageById(text.id)!.textContent, text.textContent);
    // 重连时，路径上同尺寸但内容不同的文件不能替换原件。
    await source.writeAsBytes(bytes.reversed.toList());
    expect(await sender.syncFavorites(b), isFalse);
    expect(receiverStore.messageById(file.id)!.filePath, isNull);
    await source.delete();
    await parked.rename(source.path);
    expect(await sender.syncFavorites(b), isTrue);
    final copy = File(receiverStore.messageById(file.id)!.filePath!);
    expect(copy.path, isNot(original.path));
    expect(await original.readAsBytes(), bytes);
    expect(await copy.readAsBytes(), bytes);
    expect(receiverStore.folderOf(file.id), '资料');
    expect(await sender.syncFavorites(b), isTrue);
    expect(receiverStore.messageById(file.id)!.filePath, copy.path);
    await source.delete();
    expect(await sender.syncFavorites(b), isTrue);
    expect(
        await File(senderStore.messageById(file.id)!.filePath!).readAsBytes(),
        bytes);
    expect(receiverStore.notedMessages, hasLength(2));
    online = false;
    receiverStore.mergeFavorites(a, {'folders': {}, 'notes': {}});
    expect(receiverStore.notedMessages, hasLength(2));
    await receiverStore.flush();
    final restored = ChatStore(transferManager: receiver);
    await restored.load();
    addTearDown(restored.dispose);
    expect(
        await File(restored
                .messagesOf(a)
                .singleWhere((m) => m.id == file.id)
                .filePath!)
            .readAsBytes(),
        bytes);
  });

  test('文字聊天两端消息对齐并自动标记状态', () async {
    await senderStore.sendText(endpoint, '你好，原传聊天！');
    await waitUntil(() =>
        senderStore.messagesOf(receiverIdentity.id).last.status ==
        ChatStatus.sent);
    await waitUntil(() =>
        receiverStore.messagesOf(senderIdentity.id).last.status ==
        ChatStatus.received);
    final received = receiverStore.messagesOf(senderIdentity.id).last;
    expect(received.kind, ChatKind.text);
    expect(received.textContent, '你好，原传聊天！');
    // 两端消息 id / 传输 id 一致（同一传输在两端的锚点）。
    expect(received.id, senderStore.messagesOf(receiverIdentity.id).last.id);
    expect(received.transferId, received.id);
  });

  test('接收文件自动生成消息并带保存路径（免确认）', () async {
    final source = File(p.join(temp.path, 'chat-doc.bin'));
    await source.writeAsBytes(List<int>.generate(777, (i) => i % 256));
    final item = TransferItem(
      id: randomId(),
      name: 'chat-doc.bin',
      relativePath: 'chat-doc.bin',
      size: await source.length(),
      path: source.path,
    );
    await senderStore.sendFiles(endpoint, [item]);
    await waitUntil(() =>
        receiverStore.messagesOf(senderIdentity.id).isNotEmpty &&
        receiverStore.messagesOf(senderIdentity.id).last.status ==
            ChatStatus.received);
    final received = receiverStore.messagesOf(senderIdentity.id).last;
    expect(received.kind, ChatKind.file);
    expect(received.fileName, 'chat-doc.bin');
    expect(received.filePath, isNotNull);
    expect(await File(received.filePath!).readAsBytes(),
        await source.readAsBytes());
  });

  test('聊天记录本地持久化，重开应用不丢', () async {
    await senderStore.sendText(endpoint, '持久化测试');
    await waitUntil(() =>
        senderStore.messagesOf(receiverIdentity.id).last.status ==
        ChatStatus.sent);
    await waitUntil(() =>
        receiverStore.messagesOf(senderIdentity.id).last.status ==
        ChatStatus.received);
    await receiverStore.flush();
    await senderStore.flush();
    // 模拟发送端最后更新旧版共享索引，接收端的消息键仍在。
    final prefs = await SharedPreferences.getInstance();
    await prefs
        .setStringList('local_file_drop.chat.devices', [receiverIdentity.id]);
    final reloaded = ChatStore(transferManager: receiver);
    await reloaded.load();
    final messages = reloaded.messagesOf(senderIdentity.id);
    expect(reloaded.messagesOf(receiverIdentity.id).single.status,
        ChatStatus.sent);
    expect(messages, isNotEmpty);
    expect(messages.last.textContent, '持久化测试');
    expect(messages.last.status, ChatStatus.received);
    reloaded.dispose();
  });

  test('连续保存和清空会话不会恢复已删除的消息或残留未读标记', () async {
    await senderStore.sendText(endpoint, '清空测试');
    await waitUntil(
        () => receiverStore.devicesWithUnread.contains(senderIdentity.id));
    final saving = receiverStore.flush();
    receiverStore.clearConversation(senderIdentity.id);
    await Future.wait([saving, receiverStore.flush(), senderStore.flush()]);
    expect(receiverStore.devicesWithUnread, isEmpty);
    final reloaded = ChatStore(transferManager: receiver);
    addTearDown(reloaded.dispose);
    await reloaded.load();
    expect(reloaded.deviceIds, isNot(contains(senderIdentity.id)));
    expect(reloaded.messagesOf(receiverIdentity.id).single.textContent, '清空测试');
  });

  test('图片按扩展名识别为图片气泡', () {
    expect(chatKindIsImage('IMG_2026.jpg'), isTrue);
    expect(chatKindIsImage('photo.PNG'), isTrue);
    expect(chatKindIsImage('report.pdf'), isFalse);
    expect(chatKindIsImage('archive.zip'), isFalse);
  });
}

/// 接收目录落在临时目录。
class _ChatGateway extends PlatformGateway {
  _ChatGateway(this.root);
  final Directory root;

  @override
  Future<Directory> receiveDirectory() async {
    final dir = Directory(p.join(root.path, 'receiver'));
    await dir.create(recursive: true);
    await Directory(p.join(dir.path, '.incoming')).create(recursive: true);
    return dir;
  }
}
