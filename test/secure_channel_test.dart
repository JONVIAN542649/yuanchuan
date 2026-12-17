import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/crypto_pool.dart';
import 'package:local_file_drop/services/identity_service.dart';
import 'package:local_file_drop/services/native_aes_gcm.dart';
import 'package:local_file_drop/services/secure_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('加密通道可双向传输大二进制帧且内容一致', () async {
    final serverIdentity = await DeviceIdentity.generate('server');
    final clientIdentity = await DeviceIdentity.generate('client');
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final done = Completer<void>();
    server.listen((socket) async {
      try {
        final channel = await SecureChannel.accept(
          socket,
          identity: serverIdentity,
          authorize: (hello) async => hello.deviceId == clientIdentity.id,
        );
        final message = await channel.read();
        expect(message.type, 'binary');
        await channel.sendMessage('echo', {'ok': true}, message.payload);
        await channel.close();
        done.complete();
      } catch (error, stack) {
        done.completeError(error, stack);
      }
    });

    final socket =
        await Socket.connect(InternetAddress.loopbackIPv4, server.port);
    final channel = await SecureChannel.connect(
      socket,
      identity: clientIdentity,
      expectedDeviceId: serverIdentity.id,
      expectedPublicKey: serverIdentity.publicKey,
    );
    final payload = Uint8List.fromList(
        List<int>.generate(700000, (_) => Random.secure().nextInt(256)));
    await channel.sendMessage('binary', {'size': payload.length}, payload);
    final echo = await channel.read();
    expect(echo.type, 'echo');
    expect(echo.header['ok'], true);
    expect(echo.payload, payload);
    await channel.close();
    await done.future;
    await server.close();
  });

  test('未配对设备会被拒绝', () async {
    final serverIdentity = await DeviceIdentity.generate('server');
    final clientIdentity = await DeviceIdentity.generate('unknown');
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((socket) async {
      try {
        await SecureChannel.accept(
          socket,
          identity: serverIdentity,
          authorize: (_) async => false,
        );
      } catch (_) {
        // 预期拒绝。
      }
    });
    final socket =
        await Socket.connect(InternetAddress.loopbackIPv4, server.port);
    expect(
      () => SecureChannel.connect(socket, identity: clientIdentity),
      throwsA(isA<SocketException>()),
    );
    await server.close();
  });

  test('Windows CNG AES-GCM 与纯 Dart 字节互通且校验篡改', () async {
    final cng = WindowsCngAesGcm.tryCreate();
    if (cng == null) return;
    addTearDown(cng.close);

    final aes = AesGcm.with256bits();
    final keyBytes = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
    final secretKey = SecretKey(keyBytes);

    for (final len in [0, 17, 1024 * 1024]) {
      final plain = Uint8List.fromList(
          List<int>.generate(len, (i) => (i * 31) & 0xff));
      final nonce = Uint8List.fromList(List<int>.generate(12, (i) => i + 10));

      final cngFrame = cng.encrypt(plain, keyBytes, nonce);
      final dartPlain = await aes.decrypt(
        SecretBox(
          cngFrame.sublist(12, cngFrame.length - 16),
          nonce: cngFrame.sublist(0, 12),
          mac: Mac(cngFrame.sublist(cngFrame.length - 16)),
        ),
        secretKey: secretKey,
      );
      expect(dartPlain, plain);

      final dartBox = await aes.encrypt(plain, secretKey: secretKey, nonce: nonce);
      final dartFrame = Uint8List.fromList([
        ...nonce,
        ...dartBox.cipherText,
        ...dartBox.mac.bytes,
      ]);
      expect(cng.decrypt(dartFrame, keyBytes), plain);

      final tampered = Uint8List.fromList(cngFrame)..[cngFrame.length - 1] ^= 1;
      expect(() => cng.decrypt(tampered, keyBytes), throwsStateError);
    }
  });

  test('CryptoPool.dispose 正常释放且拒绝后续请求', () async {
    final pool = CryptoPool(workers: 2);
    final key = Uint8List(32);
    final frame = await pool.encryptFrame(Uint8List.fromList([1, 2, 3]), key);
    expect(await pool.decryptFrame(frame, key), [1, 2, 3]);
    await pool.dispose();
    await expectLater(
      pool.encryptFrame(Uint8List.fromList([4]), key),
      throwsStateError,
    );
  });
}
