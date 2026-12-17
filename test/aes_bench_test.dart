import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/crypto_pool.dart';

void main() {
  test('AES-GCM 1MiB 加解密耗时（纯 Dart vs CryptoPool 原生池）', () async {
    final aes = AesGcm.with256bits();
    final key = await aes.newSecretKey();
    final keyBytes = Uint8List.fromList(await key.extractBytes());
    final chunk = Uint8List(1024 * 1024);
    final nonce = Uint8List(12);

    var watch = Stopwatch()..start();
    final boxes = <SecretBox>[];
    for (var i = 0; i < 16; i++) {
      boxes.add(await aes.encrypt(chunk, secretKey: key, nonce: nonce));
    }
    watch.stop();
    // ignore: avoid_print
    print('纯Dart加密 16×1MiB: ${watch.elapsedMilliseconds}ms（均 ${(watch.elapsedMilliseconds / 16).toStringAsFixed(1)}ms/块）');

    watch = Stopwatch()..start();
    for (final box in boxes) {
      await aes.decrypt(box, secretKey: key);
    }
    watch.stop();
    // ignore: avoid_print
    print('纯Dart解密 16×1MiB: ${watch.elapsedMilliseconds}ms（均 ${(watch.elapsedMilliseconds / 16).toStringAsFixed(1)}ms/块）');

    final pool = CryptoPool(workers: 4);
    addTearDown(pool.dispose);
    // Warm up isolates.
    await pool.encryptFrame(Uint8List(64), keyBytes);

    watch = Stopwatch()..start();
    final frames = await Future.wait([
      for (var i = 0; i < 16; i++) pool.encryptFrame(chunk, keyBytes),
    ]);
    watch.stop();
    // ignore: avoid_print
    print('CryptoPool加密 16×1MiB: ${watch.elapsedMilliseconds}ms（均 ${(watch.elapsedMilliseconds / 16).toStringAsFixed(1)}ms/块）');

    watch = Stopwatch()..start();
    await Future.wait([
      for (final f in frames) pool.decryptFrame(f, keyBytes),
    ]);
    watch.stop();
    // ignore: avoid_print
    print('CryptoPool解密 16×1MiB: ${watch.elapsedMilliseconds}ms（均 ${(watch.elapsedMilliseconds / 16).toStringAsFixed(1)}ms/块）');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
