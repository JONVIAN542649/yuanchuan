import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/relay_service.dart';

/// 用真实 relay.py 起本地服务，验证 Dart 客户端的中继协议：
/// ROOM 直桥、LISTEN+INCOMING+BRIDGE 桥接、key 规则。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Process? relay;
  late int port;
  const host = '127.0.0.1';

  setUpAll(() async {
    final python = await _resolvePython();
    final process = await Process.start(
      python,
      ['tool/relay.py'],
      environment: {'YUANCHUAN_RELAY_HOST': host, 'YUANCHUAN_RELAY_PORT': '0'},
    );
    relay = process;
    process.stderr.transform(utf8.decoder).listen(stderr.write);
    // 等操作系统分配端口，既避免固定端口冲突，也不用猜测启动耗时。
    final line = await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 15));
    port = int.parse(line);
  });

  tearDownAll(() async {
    final process = relay;
    if (process == null) return;
    process.kill();
    await process.exitCode.timeout(const Duration(seconds: 5));
  });

  test('key 规则：数据房间按设备 id、配对房间按令牌', () {
    expect(RelayService.dataKey('device-1'), 'D:device-1');
    expect(RelayService.pairingKey('123456'), 'P:123456');
    expect(RelayService.defaultRelayAddress,
        '${RelayService.defaultRelayHost}:${RelayService.defaultRelayPort}');
  });

  test('ROOM 直桥：双方字节互通', () async {
    final a = await RelayService.dial('t-direct-room', host: host, port: port);
    final b = await RelayService.dial('t-direct-room', host: host, port: port);
    final readerA = StreamIterator<List<int>>(a);
    final readerB = StreamIterator<List<int>>(b);

    a.add('ping-a'.codeUnits);
    b.add('ping-b'.codeUnits);
    await a.flush();
    await b.flush();

    expect(
      await readerB.moveNext().timeout(const Duration(seconds: 10)),
      isTrue,
    );
    expect(String.fromCharCodes(readerB.current), contains('ping-a'));
    expect(
      await readerA.moveNext().timeout(const Duration(seconds: 10)),
      isTrue,
    );
    expect(String.fromCharCodes(readerA.current), contains('ping-b'));

    await a.close();
    await b.close();
  });

  test('LISTEN + INCOMING + BRIDGE：监听端按通知开桥', () async {
    final listener = await Socket.connect(host, port);
    listener.add('LISTEN t-listen-room\n'.codeUnits);
    await listener.flush();
    final listenerReader = StreamIterator<List<int>>(listener);

    final dialer =
        await RelayService.dial('t-listen-room', host: host, port: port);
    final dialerReader = StreamIterator<List<int>>(dialer);

    expect(
      await listenerReader.moveNext().timeout(const Duration(seconds: 10)),
      isTrue,
    );
    expect(
      String.fromCharCodes(listenerReader.current).trim(),
      'INCOMING t-listen-room',
    );

    final bridge = await Socket.connect(host, port);
    bridge.add('BRIDGE t-listen-room\n'.codeUnits);
    await bridge.flush();
    final bridgeReader = StreamIterator<List<int>>(bridge);

    dialer.add('dialer-payload'.codeUnits);
    await dialer.flush();
    expect(
      await bridgeReader.moveNext().timeout(const Duration(seconds: 10)),
      isTrue,
    );
    expect(
        String.fromCharCodes(bridgeReader.current), contains('dialer-payload'));

    bridge.add('bridge-response'.codeUnits);
    await bridge.flush();
    expect(
      await dialerReader.moveNext().timeout(const Duration(seconds: 10)),
      isTrue,
    );
    expect(String.fromCharCodes(dialerReader.current),
        contains('bridge-response'));

    await listener.close();
    await dialer.close();
    await bridge.close();
  });
}

Future<String> _resolvePython() async {
  for (final candidate in [
    if (Platform.isWindows) ['py', '-3'],
    ['python3'],
    ['python'],
  ]) {
    try {
      // Windows 的 python.exe 有时只是商店别名。使用解释器真路径，
      // 这样 teardown 也能正确关闭服务进程，避免只停止启动器。
      final result = await Process.run(
          candidate.first,
          [
            ...candidate.skip(1),
            '-c',
            'import sys; print(sys.executable) if sys.version_info >= (3, 9) else sys.exit(1)',
          ],
          environment: {'PYTHONIOENCODING': 'utf-8'},
          stdoutEncoding: utf8);
      final executable = result.stdout.toString().trim();
      if (result.exitCode == 0 && File(executable).existsSync()) {
        return executable;
      }
    } catch (_) {}
  }
  fail('未找到 Python 3.9+（py、python3 或 python），无法启动 tool/relay.py');
}
