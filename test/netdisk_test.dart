import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/netdisk/baidu.dart';
import 'package:local_file_drop/services/netdisk/common.dart';
import 'package:local_file_drop/services/netdisk/downloader.dart';
import 'package:local_file_drop/services/netdisk/xunlei.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _LoopbackProvider implements NetdiskProvider {
  _LoopbackProvider(this.url);
  final String url;

  @override
  Future<DirectLink> link(ShareSession session, NetdiskFile file) async =>
      DirectLink(url: '$url/${file.id}', headers: {});

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _wait(NdTask task) async {
  final until = DateTime.now().add(const Duration(seconds: 10));
  while (task.state != NdTaskState.done && task.state != NdTaskState.failed) {
    if (DateTime.now().isAfter(until)) fail('任务没有完成：${task.state}');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  // 这里只使用普通 test 和 mock 偏好，不安装会拦截本机 HTTP 回环的 widget binding。

  test('长分享文案会跳过无关网址，只识别支持的网盘域名', () {
    final parsed = parseShareLink(
        '说明 https://example.org/ 链接 https://pan.baidu.com/s/1abc_xyz?pwd=A1b2');
    expect(parsed?.shareId, 'abc_xyz');
    expect(parsed?.pwd, 'A1b2');
    expect(parseShareLink('https://otherpan.baidu.com/s/1abc'), isNull);
    expect(
        parseShareLink('https://pan.xunlei.com/s/abc 提取码：1Ab2')?.pwd, '1Ab2');
  });

  test('仅给百度账号错误显示网页验证入口', () {
    for (final code in [-6, 8888, 9013, 9019]) {
      expect(BaiduProvider.needsVerification('操作失败（errno=$code）'), isTrue);
    }
    expect(BaiduProvider.needsVerification('提取码不对（errno=-9）'), isFalse);
  });

  test('迅雷解析嵌套登录数据时保留外层设备信息', () {
    final data = XunleiProvider.parsePasted(jsonEncode({
      'device_id': 'test-device',
      'credentials': {'access_token': 'test-access'},
    }));
    expect(data['device'], 'test-device');
  });

  test('文件夹名不能跳出保存目录，保留普通中文文件名', () {
    for (final name in ['..', '.', '../x', r'..\x', 'CON.txt', '  ..  ']) {
      final safe = NetdiskDownloader.safeName(name);
      expect(p.basename(safe), safe);
      expect(['..', '.', '', 'CON.txt'], isNot(contains(safe)));
    }
    expect(NetdiskDownloader.safeName('资料.pdf'), '资料.pdf');
  });

  group('本机回环下载', () {
    late Directory dir;
    late HttpServer server;
    late NetdiskDownloader dl;
    late List<String?> ranges;
    late void Function(HttpRequest) serve;

    NdTask enqueue(String id,
        {int size = 4, NetdiskPlatform platform = NetdiskPlatform.baidu}) {
      final session =
          ShareSession(platform: platform, shareId: 'local', token: '');
      final file =
          NetdiskFile(id: id, name: '文件.bin', size: size, isDir: false);
      dl.add(session, file, dir: dir.path);
      return dl.tasks.first;
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      dir = await Directory.systemTemp.createTemp('yc_dl_');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      ranges = [];
      server.listen((req) {
        ranges.add(req.headers.value('range'));
        serve(req);
        unawaited(req.response.close());
      });
      dl = NetdiskDownloader.forTesting();
      final local = _LoopbackProvider('http://127.0.0.1:${server.port}');
      for (final platform in NetdiskPlatform.values) {
        dl.providers[platform] = local;
      }
    });

    tearDown(() async {
      await server.close(force: true);
      await dl.flush();
      dl.dispose();
      await dir.delete(recursive: true);
    });

    test('同名并发任务与原有文件互不覆盖，百度每个文件只请求一次', () async {
      final old = File(p.join(dir.path, '文件.bin'))..writeAsStringSync('keep');
      serve = (req) => req.response.write(req.uri.path.substring(1));
      final first = enqueue('abcd');
      final second = enqueue('efgh');
      await Future.wait([_wait(first), _wait(second)]);
      expect(first.state, NdTaskState.done, reason: first.error);
      expect(second.state, NdTaskState.done, reason: second.error);
      expect(ranges, [null, null]);
      expect(old.readAsStringSync(), 'keep');
      expect(File(first.savePath).readAsStringSync(), 'abcd');
      expect(File(second.savePath).readAsStringSync(), 'efgh');
    });

    test('百度拒绝把验证页面和长度错误的响应标记为已完成', () async {
      serve = (req) {
        req.response.headers.contentType = ContentType.html;
        req.response.write('html');
      };
      final task = enqueue('page');
      await _wait(task);
      expect(task.state, NdTaskState.failed);
      expect(task.error, contains('网页'));
      serve = (req) => req.response.write('bad');
      dl.resume(task);
      await _wait(task);
      expect(task.state, NdTaskState.failed);
      expect(File(task.savePath).existsSync(), isFalse);
    });

    test('恢复时跳过损坏任务，续传拒绝错误偏移并可重试', () async {
      final initial = enqueue('resume');
      dl.pause(initial);
      await dl.flush();
      final prefs = await SharedPreferences.getInstance();
      final list = jsonDecode(prefs.getString('netdisk.tasks')!) as List;
      await prefs.setString('netdisk.tasks', jsonEncode([{}, ...list]));
      final part = File('${initial.savePath}.part')..writeAsStringSync('ab');
      final restored = NetdiskDownloader.forTesting();
      restored.providers.addAll(dl.providers);
      await restored.restore();
      final task = restored.tasks.single;
      expect(task.received, 2);
      var valid = false;
      serve = (req) {
        req.response.statusCode = 206;
        req.response.headers
            .set('content-range', valid ? 'bytes 2-3/4' : 'bytes 0-1/4');
        req.response.write('cd');
      };
      restored.resume(task);
      await _wait(task);
      expect(task.state, NdTaskState.failed);
      expect(part.readAsStringSync(), 'ab');
      valid = true;
      restored.resume(task);
      await _wait(task);
      expect(task.state, NdTaskState.done, reason: task.error);
      expect(ranges, ['bytes=2-', 'bytes=2-']);
      expect(File(task.savePath).readAsStringSync(), 'abcd');
      await restored.flush();
      restored.dispose();
    });

    test('不支持分片时复用第一次完整响应', () async {
      serve = (req) => req.response.write('abcd');
      final task = enqueue('full', platform: NetdiskPlatform.quark);
      await _wait(task);
      expect(task.state, NdTaskState.done, reason: task.error);
      expect(ranges, ['bytes=0-0']);
      expect(File(task.savePath).readAsStringSync(), 'abcd');
    });

    test('多分片写入后逐字节核对文件', () async {
      final bytes = Uint8List.fromList(List.generate(2200000, (i) => i % 251));
      serve = (req) {
        final range = req.headers.value('range')!.substring(6).split('-');
        final start = int.parse(range.first);
        final end = int.parse(range.last);
        req.response.statusCode = 206;
        req.response.headers
            .set('content-range', 'bytes $start-$end/${bytes.length}');
        req.response.add(bytes.sublist(start, end + 1));
      };
      final task = enqueue('chunks',
          size: bytes.length, platform: NetdiskPlatform.xunlei);
      await _wait(task);
      expect(task.state, NdTaskState.done, reason: task.error);
      expect(ranges, hasLength(4));
      final saved = await File(task.savePath).readAsBytes();
      expect(saved.length, bytes.length);
      for (var i = 0; i < bytes.length; i++) {
        if (bytes[i] != saved[i]) fail('文件在第 $i 字节不一致');
      }
    });

    test('百度手动转存匹配与迅雷签名覆盖解析', () {
      const src = NetdiskFile(id: '1', name: 'film.mp4', size: 100, isDir: false);
      expect(
          BaiduProvider.matchesSavedFile(
              src, const NetdiskFile(id: '/$netdiskTempDir/film.mp4', name: 'film.mp4', size: 100, isDir: false)),
          isTrue);
      expect(
          BaiduProvider.matchesSavedFile(
              src, const NetdiskFile(id: '/film.mp4', name: 'film.mp4', size: 100, isDir: false)),
          isTrue);
      expect(
          BaiduProvider.matchesSavedFile(
              src, const NetdiskFile(id: '/other/film.mp4', name: 'film.mp4', size: 100, isDir: false)),
          isFalse);
      expect(
          BaiduProvider.matchesSavedFile(
              src, const NetdiskFile(id: '/film.mp4', name: 'film.mp4', size: 99, isDir: false)),
          isFalse);

      final parsed = XunleiProvider.parseSignConfig('{"version":"2.0.0","salts":["a","b"]}');
      expect(parsed?.version, '2.0.0');
      expect(parsed?.salts, ['a', 'b']);
      expect(XunleiProvider.parseSignConfig('{"version":"","salts":[]}'), isNull);
      expect(XunleiProvider.parseSignConfig('not json'), isNull);
    });
  });
}
