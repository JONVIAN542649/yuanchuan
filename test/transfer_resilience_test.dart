import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/models/transfer_models.dart';
import 'package:local_file_drop/services/device_store.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/platform_gateway.dart';
import 'package:local_file_drop/services/secure_channel.dart';
import 'package:local_file_drop/services/transfer_manager.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// 0.4.2 稳定性修复回归：断线保留断点、读超时、握手被拒快速失败。
class _Gateway extends PlatformGateway {
  _Gateway(this.root, {this.readDelay = Duration.zero, this.onReadChunk});
  final Directory root;
  final Duration readDelay;
  final void Function(int offset)? onReadChunk;
  bool _hashing = false;

  @override
  Future<({String hash, int size})> hashItem(TransferItem item) async {
    _hashing = true;
    try {
      return await super.hashItem(item);
    } finally {
      _hashing = false;
    }
  }


  @override
  Future<Uint8List> readChunk(TransferItem item, int offset, int length) async {
    if (!_hashing) onReadChunk?.call(offset);
    if (readDelay > Duration.zero) await Future<void>.delayed(readDelay);
    return super.readChunk(item, offset, length);
  }

  @override
  Future<Directory> receiveDirectory() async {
    await root.create(recursive: true);
    await Directory(p.join(root.path, '.incoming')).create(recursive: true);
    return root;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late DeviceIdentity senderIdentity;
  late DeviceIdentity receiverIdentity;
  late TransferManager receiver;
  late _Gateway receiverGateway;
  late DiscoveredDevice endpoint;
  final managers = <TransferManager>[];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('yuanchuan_resilience_test');
    senderIdentity = await DeviceIdentity.generate('sender');
    receiverIdentity = await DeviceIdentity.generate('receiver');
    receiverGateway = _Gateway(Directory(p.join(temp.path, 'receiver')));
    receiver = TransferManager(
      identity: receiverIdentity,
      gateway: receiverGateway,
      deviceStore: DeviceStore(),
      endpointFor: (_) => null,
      readTimeout: const Duration(seconds: 2),
      authorize: (hello) async =>
          hello.deviceId == senderIdentity.id &&
          base64Encode(hello.publicKey) == senderIdentity.publicKeyBase64,
    );
    await receiver.start(port: 0);
    managers.add(receiver);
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
  });

  tearDown(() async {
    for (final manager in managers) {
      await manager.close();
    }
    managers.clear();
    for (var attempt = 0; attempt < 5; attempt++) {
      try {
        if (await temp.exists()) await temp.delete(recursive: true);
        return;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
  });

  Future<TransferManager> newSender(
    DeviceIdentity identity, {
    Duration readDelay = Duration.zero,
    void Function(int offset)? onReadChunk,
  }) async {
    final manager = TransferManager(
      identity: identity,
      gateway: _Gateway(Directory(p.join(temp.path, 'sender')),
          readDelay: readDelay, onReadChunk: onReadChunk),
      deviceStore: DeviceStore(),
      endpointFor: (_) => endpoint,
      authorize: (_) async => false,
    );
    await manager.start(port: 0);
    managers.add(manager);
    return manager;
  }

  Future<TransferItem> makeFile(String name, int size, {String? id}) async {
    final source = File(p.join(temp.path, name));
    final random = Random.secure();
    final bytes = Uint8List(size);
    for (var index = 0; index < size; index++) {
      bytes[index] = random.nextInt(256);
    }
    await source.writeAsBytes(bytes, flush: true);
    return TransferItem(
      id: id ?? randomId(),
      name: name,
      relativePath: name,
      size: size,
      path: source.path,
    );
  }

  Future<void> waitUntil(bool Function() condition,
      {Duration limit = const Duration(seconds: 15)}) async {
    final deadline = DateTime.now().add(limit);
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('等待超时；receiver=${receiver.records.map((r) => '${r.status}/${r.error}/${r.bytesTransferred}').join(',')}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  File partOf(String id) =>
      File(p.join(receiverGateway.root.path, '.incoming', '$id.part'));

  test('传输中途断线：接收端保留 .part，重连后从断点续传完成', () async {
    const chunkSize = 1024 * 1024;
    final item = await makeFile('drop.bin', 6 * chunkSize + 5);
    final bytes = await File(item.path!).readAsBytes();
    final socket = await Socket.connect(endpoint.host, endpoint.port);
    addTearDown(socket.destroy);
    final channel = await SecureChannel.connect(
      socket,
      identity: senderIdentity,
      expectedDeviceId: receiverIdentity.id,
      expectedPublicKey: base64Decode(receiverIdentity.publicKeyBase64),
    );
    await channel.sendJson('offer', {
      'id': item.id,
      'name': item.name,
      'relativePath': item.relativePath,
      'size': item.size,
      'sha256': sha256.convert(bytes).toString(),
      'kind': 'file',
      'pipeline': 1,
    });
    expect((await channel.read()).type, 'accept');
    await channel.sendMessage('chunk', {'id': item.id, 'offset': 0},
        Uint8List.sublistView(bytes, 0, chunkSize));
    final ack = await channel.read();
    expect(ack.type, 'chunkAck');
    expect(ack.header['offset'], chunkSize);
    // Cut the connection after one acknowledged chunk, without sending cancel.
    socket.destroy();

    await waitUntil(
        () => receiver.records.single.status == TransferStatus.failed);
    expect(receiver.records.single.bytesTransferred, chunkSize);
    expect(await partOf(item.id).exists(), isTrue,
        reason: '断线不应删除半截文件');
    expect(await partOf(item.id).length(), chunkSize);

    // Reconnect with the same transfer id and verify the actual resumed read.
    int? firstOffset;
    final second = await newSender(senderIdentity, onReadChunk: (offset) {
      firstOffset ??= offset;
    });
    await second
        .sendItems([item], endpoint)
        .timeout(const Duration(seconds: 30));
    expect(second.records.single.status, TransferStatus.completed);
    expect(firstOffset, chunkSize);
    final received = File(p.join(receiverGateway.root.path, item.name));
    expect(sha256.convert(await received.readAsBytes()),
        sha256.convert(await File(item.path!).readAsBytes()));
  });

  test('发送端半开静默：接收端读超时后标记中断并保留断点，不永久卡住', () async {
    final item = await makeFile('silent.bin', 3 * 1024 * 1024);
    final bytes = await File(item.path!).readAsBytes();
    final socket = await Socket.connect(endpoint.host, endpoint.port);
    final channel = await SecureChannel.connect(
      socket,
      identity: senderIdentity,
      expectedDeviceId: receiverIdentity.id,
      expectedPublicKey: base64Decode(receiverIdentity.publicKeyBase64),
    );
    await channel.sendJson('offer', {
      'id': item.id,
      'name': item.name,
      'relativePath': item.relativePath,
      'size': item.size,
      'sha256': sha256.convert(bytes).toString(),
      'kind': 'file',
      'pipeline': 1,
    });
    final accept = await channel.read();
    expect(accept.type, 'accept');
    await channel.sendMessage('chunk', {'id': item.id, 'offset': 0},
        Uint8List.sublistView(bytes, 0, 1024 * 1024));
    expect((await channel.read()).type, 'chunkAck');
    // 之后不再发送任何数据，也不关闭连接（模拟半开）。
    await waitUntil(
        () =>
            receiver.records.isNotEmpty &&
            receiver.records.single.status == TransferStatus.failed,
        limit: const Duration(seconds: 10));
    expect(receiver.records.single.bytesTransferred, 1024 * 1024);
    expect(await partOf(item.id).exists(), isTrue);
    await expectLater(
      channel.read().timeout(const Duration(seconds: 3)),
      throwsA(isA<SocketException>()),
    );
    await channel.close();
  });

  test('握手被拒（未配对/密钥不符）立即失败并给出原因，不无限等待', () async {
    final stranger = await DeviceIdentity.generate('stranger');
    final sender = await newSender(stranger);
    final item = await makeFile('reject.bin', 1024);
    final watch = Stopwatch()..start();
    await sender
        .sendItems([item], endpoint)
        .timeout(const Duration(seconds: 10));
    expect(watch.elapsed, lessThan(const Duration(seconds: 8)));
    expect(sender.records.single.status, TransferStatus.failed);
    expect(sender.records.single.error, contains('无法建立加密连接'));
  });

  test('发送端主动取消仍会清理接收端半截文件', () async {
    final sender = await newSender(senderIdentity,
        readDelay: const Duration(milliseconds: 80));
    final item = await makeFile('cancel2.bin', 4 * 1024 * 1024);
    final sending = sender.sendItems([item], endpoint);
    await waitUntil(() =>
        receiver.records.isNotEmpty &&
        receiver.records.single.bytesTransferred > 0);
    await sender.cancel(item.id);
    await sending.timeout(const Duration(seconds: 15));
    await waitUntil(
        () => receiver.records.single.status == TransferStatus.cancelled);
    await waitUntil(() => !partOf(item.id).existsSync());
  });
}
