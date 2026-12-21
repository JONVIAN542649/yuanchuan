import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'baidu.dart';
import 'common.dart';
import 'quark.dart';
import 'xunlei.dart';

enum NdTaskState { waiting, resolving, running, paused, done, failed }

/// 一个下载任务。
class NdTask {
  NdTask({
    required this.session,
    required this.file,
    required this.savePath,
  });

  final ShareSession session;
  final NetdiskFile file;
  String savePath;

  NdTaskState state = NdTaskState.waiting;
  int total = 0;
  int received = 0;
  double speed = 0; // 字节/秒
  String? error;

  DirectLink? _link;
  NetdiskFile? _savedFile;
  DateTime? _linkAt;
  List<_Chunk> _chunks = [];
  final List<HttpClient> _clients = [];
  bool _stop = false;

  /// 上一轮下载还没完全退出（暂停后立刻点继续时，等它退干净再开始）。
  Completer<void>? _running;
  bool get _busy => _running != null;
  bool _resumeWanted = false;
  bool _removing = false;
  bool _finishing = false;

  double get progress =>
      total <= 0 ? 0 : (received / total).clamp(0, 1).toDouble();

  String get stateLabel {
    switch (state) {
      case NdTaskState.waiting:
        return '等待中';
      case NdTaskState.resolving:
        return '正在获取下载地址…';
      case NdTaskState.running:
        return '下载中';
      case NdTaskState.paused:
        return '已暂停';
      case NdTaskState.done:
        return '已完成';
      case NdTaskState.failed:
        return error ?? '失败';
    }
  }
}

class _Chunk {
  _Chunk(this.start, this.end, this.done);

  final int start;
  final int end; // 含
  int done;

  bool get finished => start + done > end;

  Map<String, int> toJson() => {'s': start, 'e': end, 'd': done};
}

/// 内置网盘下载管理：同时下 2 个文件，按网盘选择连接数，支持暂停 / 继续 / 断点续传。
class NetdiskDownloader extends ChangeNotifier {
  NetdiskDownloader._();

  @visibleForTesting
  NetdiskDownloader.forTesting();

  static final instance = NetdiskDownloader._();

  static int threadsFor(NetdiskPlatform platform) => switch (platform) {
        NetdiskPlatform.baidu => 1,
        NetdiskPlatform.xunlei => 8,
        NetdiskPlatform.quark => 32,
      };
  static const maxParallel = 2;
  static const _minChunk = 1024 * 1024;

  final providers = <NetdiskPlatform, NetdiskProvider>{
    NetdiskPlatform.baidu: BaiduProvider(),
    NetdiskPlatform.quark: QuarkProvider(),
    NetdiskPlatform.xunlei: XunleiProvider(),
  };

  final List<NdTask> tasks = [];

  NetdiskProvider provider(NetdiskPlatform platform) => providers[platform]!;

  static const _dirKey = 'netdisk.saveDir';
  static const _tasksKey = 'netdisk.tasks';

  /// 系统默认：下载\YuanChuan\网盘
  static String get systemDir {
    if (Platform.isAndroid) return '/storage/emulated/0/Download/YuanChuan/网盘';
    final home = Platform.environment['USERPROFILE'] ?? Directory.current.path;
    return p.join(home, 'Downloads', 'YuanChuan', '网盘');
  }

  static String? _customDir;

  /// 当前保存目录（用户可在下载页里改）。
  static String get defaultDir => _customDir ?? systemDir;

  Future<void> setSaveDir(String? dir) async {
    final prefs = await SharedPreferences.getInstance();
    if (dir == null || dir.trim().isEmpty) {
      _customDir = null;
      await prefs.remove(_dirKey);
    } else {
      _customDir = dir.trim();
      await prefs.setString(_dirKey, _customDir!);
    }
    notifyListeners();
  }

  bool _restored = false;

  /// 启动后恢复保存目录和没下完的任务（都显示为“已暂停”，点继续接着下）。
  Future<void> restore() async {
    if (_restored) return;
    _restored = true;
    final prefs = await SharedPreferences.getInstance();
    _customDir = prefs.getString(_dirKey);
    final raw = prefs.getString(_tasksKey);
    if (raw == null) {
      super.notifyListeners();
      return;
    }
    try {
      final list = jsonDecode(raw);
      if (list is! List) return;
      for (final item in list) {
        if (item is! Map<String, dynamic>) continue;
        try {
          final task = NdTask(
            session:
                ShareSession.fromJson(item['session'] as Map<String, dynamic>),
            file: NetdiskFile.fromJson(item['file'] as Map<String, dynamic>),
            savePath: item['savePath'] as String,
          );
          task.total = (item['total'] as num?)?.toInt() ?? 0;
          final done = item['done'] == true;
          task.state = done ? NdTaskState.done : NdTaskState.paused;
          if (done) {
            task.received = task.total;
          } else {
            if (_reserved(task.savePath)) {
              task.savePath = _unique(task.savePath);
            }
            final part = File('${task.savePath}.part');
            if (task.session.platform == NetdiskPlatform.baidu &&
                part.existsSync()) {
              task.received = part.lengthSync();
            }
            try {
              final meta = File('${task.savePath}.part.json');
              if (meta.existsSync()) {
                final json = jsonDecode(meta.readAsStringSync());
                if (json is Map && json['chunks'] is List) {
                  task.received = (json['chunks'] as List)
                      .fold<int>(0, (sum, c) => sum + ((c as Map)['d'] as int));
                }
              }
            } catch (_) {}
          }
          tasks.add(task);
        } on Object {
          // 单条损坏的历史任务不应导致其余任务丢失。
          continue;
        }
      }
      super.notifyListeners();
    } catch (_) {}
  }

  Timer? _saveTimer;
  Future<void> _pending = Future.value();

  void _persist() {
    _saveTimer ??= Timer(const Duration(seconds: 2), () => unawaited(flush()));
  }

  Future<void> flush() {
    if (_saveTimer == null) return _pending;
    _saveTimer?.cancel();
    _saveTimer = null;
    _pending = _pending.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      final list = [
        // 未完成任务不能受已完成历史的显示上限影响。
        for (final (index, task) in tasks.indexed)
          if (task.state != NdTaskState.done || index < 300)
            {
              'session': task.session.toJson(),
              'file': task.file.toJson(),
              'savePath': task.savePath,
              'total': task.total,
              'done': task.state == NdTaskState.done,
            }
      ];
      if (!await prefs.setString(_tasksKey, jsonEncode(list))) {
        throw StateError('无法保存下载任务');
      }
    }).catchError((Object error) {
      debugPrint('保存下载任务失败：$error');
    });
    return _pending;
  }

  @override
  void notifyListeners() {
    super.notifyListeners();
    _persist();
  }

  void add(ShareSession session, NetdiskFile file, {String? dir}) {
    final folder = dir ?? defaultDir;
    final path = p.join(folder, safeName(file.name));
    tasks.insert(
        0,
        NdTask(
            session: session,
            file: file,
            savePath: _available(path) ? path : _unique(path)));
    notifyListeners();
    _pump();
  }

  void pause(NdTask task) {
    if (task._finishing) return;
    if (task.state != NdTaskState.running &&
        task.state != NdTaskState.waiting &&
        task.state != NdTaskState.resolving) {
      return;
    }
    task._stop = true;
    for (final client in task._clients) {
      client.close(force: true);
    }
    task.state = NdTaskState.paused;
    task.speed = 0;
    notifyListeners();
    _pump();
  }

  void resumeSaved(NdTask task, NetdiskFile saved) {
    if (task.state != NdTaskState.failed || task.session.platform != NetdiskPlatform.baidu ||
        !BaiduProvider.matchesSavedFile(task.file, saved)) {
      return;
    }
    task._savedFile = saved;
    task._link = null;
    resume(task);
  }

  void resume(NdTask task) {
    if (task._removing || !tasks.contains(task)) return;
    if (task.state != NdTaskState.paused && task.state != NdTaskState.failed) {
      return;
    }
    if (task._busy) {
      task._resumeWanted = true;
      return;
    }
    task.state = NdTaskState.waiting;
    task.error = null;
    notifyListeners();
    _pump();
  }

  Future<void> remove(NdTask task, {bool deleteFile = true}) async {
    if (!tasks.contains(task) || task._removing || task._finishing) return;
    task._removing = true;
    task._resumeWanted = false;
    pause(task);
    await task._running?.future;
    if (!tasks.remove(task)) return;
    notifyListeners();
    if (deleteFile && task.state != NdTaskState.done) {
      for (final path in [
        '${task.savePath}.part',
        '${task.savePath}.part.json'
      ]) {
        try {
          await File(path).delete();
        } catch (_) {}
      }
    }
  }

  void clearFinished() {
    tasks.removeWhere((task) => task.state == NdTaskState.done);
    notifyListeners();
  }

  void _pump() {
    final running = tasks
        .where((t) =>
            t.state == NdTaskState.running || t.state == NdTaskState.resolving)
        .length;
    var free = maxParallel - running;
    for (final task in tasks.reversed) {
      if (free <= 0) break;
      if (task.state != NdTaskState.waiting) continue;
      free--;
      unawaited(_run(task));
    }
  }

  Future<void> _run(NdTask task) async {
    task._running = Completer<void>();
    task._stop = false;
    task._clients.clear();
    task.state = NdTaskState.resolving;
    notifyListeners();
    try {
      final linkAge = task._linkAt == null
          ? null
          : DateTime.now().difference(task._linkAt!);
      // 直链一般几个小时内有效，超过 1 小时重新取。
      if (task._link == null || linkAge == null || linkAge.inMinutes > 60) {
        final service = provider(task.session.platform);
        final saved = task._savedFile;
        task._link = saved != null && service is BaiduProvider
            ? await service.savedLink(task.file, saved)
            : await service.link(task.session, task.file);
        task._linkAt = DateTime.now();
      }
      if (task._stop) return;
      await _download(task);
      if (task._stop) return;
      task.state = NdTaskState.done;
      task.speed = 0;
      final cleanup = task._link?.cleanup;
      if (cleanup != null) unawaited(cleanup());
    } catch (error) {
      if (task._stop) return;
      task.state = NdTaskState.failed;
      task.speed = 0;
      task.error = error is NetdiskException ? error.message : '下载失败：$error';
      // 失败后下次重新取直链（可能过期了）。
      task._link = null;
    } finally {
      task._running!.complete();
      task._running = null;
      for (final client in task._clients) {
        client.close(force: true);
      }
      task._clients.clear();
      if (task._resumeWanted) {
        task._resumeWanted = false;
        if (task.state == NdTaskState.paused) {
          task.state = NdTaskState.waiting;
          task.error = null;
        }
      }
      notifyListeners();
      _pump();
    }
  }

  Future<void> _download(NdTask task) async {
    final link = task._link!;
    await Directory(p.dirname(task.savePath)).create(recursive: true);
    if (task._stop) return;
    final part = File('${task.savePath}.part');
    final meta = File('${task.savePath}.part.json');

    // 百度：不分段、不改请求，像普通浏览器一样单线程直接下（多连接会被判违规）。
    if (task.session.platform == NetdiskPlatform.baidu) {
      task.total = task.file.size;
      await _single(task, link, part, resume: true);
      if (task._stop) return;
      await _finish(task, part);
      return;
    }

    // 探测大小和是否支持分片。
    var total = task.file.size;
    final probe = await _open(task, link, 0, 0);
    if (probe.statusCode == 200) {
      // 服务器忽略了 Range，直接消费这次响应，避免下载两遍。
      task.total = total;
      await _single(task, link, part, initial: probe);
    } else {
      if (probe.statusCode != 206) {
        throw NetdiskException(_httpError(probe.statusCode));
      }
      total = _range(probe, 0, 0, total);
      await probe.drain<void>().timeout(const Duration(seconds: 30));
      if (task._stop) return;
      task.total = total;
      final threads = threadsFor(task.session.platform);
      task._chunks = await _loadChunks(meta, part, total, threads);
      if (task._stop) return;
      task.received = task._chunks.fold(0, (sum, c) => sum + c.done);
      task.state = NdTaskState.running;
      notifyListeners();
      // append 模式打开：不截断已下载的部分，写入前 setPosition 到分片位置。
      final handle = await part.open(mode: FileMode.append);
      final lock = _Lock();
      final speed = _speedTimer(task);
      try {
        final pending = task._chunks.where((c) => !c.finished).toList();
        var next = 0;
        Future<void> worker() async {
          while (!task._stop) {
            if (next >= pending.length) return;
            final chunk = pending[next++];
            await _chunk(task, link, chunk, handle, lock, meta);
          }
        }

        final count = threads < pending.length ? threads : pending.length;
        await Future.wait(List.generate(count, (_) => worker()));
      } finally {
        speed.cancel();
        try {
          await lock.run(() => handle.flush());
        } finally {
          await handle.close();
        }
        await _saveChunks(meta, task._chunks);
      }
      if (task._stop) return;
      if (task._chunks.any((c) => !c.finished)) {
        throw NetdiskException('有分片没下完，请点继续');
      }
    }

    if (task._stop) return;
    await _finish(task, part);
    if (meta.existsSync()) {
      try {
        meta.deleteSync();
      } catch (_) {}
    }
  }

  Future<void> _finish(NdTask task, File part) async {
    final size = await part.length();
    if (size != task.received || (task.total > 0 && size != task.total)) {
      throw NetdiskException('文件大小与预期不符，请重试');
    }
    if (task._stop) return;
    final target =
        FileSystemEntity.typeSync(task.savePath, followLinks: false) ==
                FileSystemEntityType.notFound
            ? task.savePath
            : _unique(task.savePath);
    // 最终改名期间不再接收暂停，避免文件已落盘而任务仍显示可续传。
    task._finishing = true;
    try {
      await part.rename(target);
      task.savePath = target;
    } finally {
      task._finishing = false;
    }
    task.total = size;
  }

  int _range(HttpClientResponse response, int from, int? to, int total) {
    final value = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
    final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(value);
    final size = int.tryParse(match?[3] ?? '') ?? 0;
    if (match == null ||
        size <= 0 ||
        (total > 0 && size != total) ||
        int.parse(match[1]!) != from ||
        int.parse(match[2]!) != (to ?? size - 1) ||
        from >= size ||
        (to != null && to >= size)) {
      throw NetdiskException('服务器返回的文件范围不正确，请重试');
    }
    return size;
  }

  Future<void> _single(NdTask task, DirectLink link, File part,
      {bool resume = false, HttpClientResponse? initial}) async {
    if (task._stop) return;
    task.state = NdTaskState.running;
    var have = resume && part.existsSync() ? part.lengthSync() : 0;
    if (task.total > 0 && have >= task.total) have = 0;
    task.received = have;
    notifyListeners();
    final response =
        initial ?? await _open(task, link, have > 0 ? have : null, null);
    final appending = have > 0 && response.statusCode == 206;
    if (appending) {
      task.total = _range(response, have, null, task.total);
    } else if (response.statusCode == 200) {
      task.received = 0;
      if (response.contentLength >= 0) {
        if (task.total > 0 && response.contentLength != task.total) {
          throw NetdiskException('下载大小与分享文件不符，请检查链接或登录状态');
        }
        task.total = response.contentLength;
      }
    } else {
      throw NetdiskException(_httpError(response.statusCode));
    }
    if (task._stop) return;
    final sink =
        await part.open(mode: appending ? FileMode.append : FileMode.write);
    final speed = _speedTimer(task);
    try {
      await for (final data in response.timeout(const Duration(seconds: 45))) {
        if (task._stop) break;
        if (task.total > 0 && task.received + data.length > task.total) {
          throw NetdiskException('下载内容超过预期大小');
        }
        await sink.writeFrom(data);
        task.received += data.length;
      }
    } finally {
      speed.cancel();
      await sink.close();
    }
  }

  Future<void> _chunk(NdTask task, DirectLink link, _Chunk chunk,
      RandomAccessFile handle, _Lock lock, File meta) async {
    var failures = 0;
    while (!task._stop && !chunk.finished) {
      try {
        final from = chunk.start + chunk.done;
        final response = await _open(task, link, from, chunk.end);
        if (response.statusCode != 206) {
          throw NetdiskException(_httpError(response.statusCode));
        }
        _range(response, from, chunk.end, task.total);
        final buffer = BytesBuilder(copy: false);
        var position = from;
        Future<void> flush() async {
          if (buffer.isEmpty) return;
          final bytes = buffer.takeBytes();
          final at = position;
          position += bytes.length;
          await lock.run(() async {
            await handle.setPosition(at);
            await handle.writeFrom(bytes);
          });
          chunk.done += bytes.length;
          task.received += bytes.length;
        }

        var sinceSave = DateTime.now();
        // 慢连接自动换线：15 秒内平均低于 12KB/s 就断开重连，换一个 CDN 节点。
        var windowStart = DateTime.now();
        var windowBytes = 0;
        await for (final data
            in response.timeout(const Duration(seconds: 45))) {
          if (task._stop) break;
          if (position + buffer.length + data.length > chunk.end + 1) {
            throw NetdiskException('分片超出预期范围');
          }
          windowBytes += data.length;
          final age = DateTime.now().difference(windowStart);
          if (age.inSeconds >= 15) {
            if (windowBytes / age.inSeconds < 12 * 1024) {
              await flush();
              throw const _SlowConnection();
            }
            windowStart = DateTime.now();
            windowBytes = 0;
          }
          buffer.add(data);
          if (buffer.length >= 512 * 1024) {
            await flush();
            if (DateTime.now().difference(sinceSave).inSeconds >= 3) {
              sinceSave = DateTime.now();
              await lock.run(() => _saveChunks(meta, task._chunks));
            }
          }
        }
        await flush();
        if (!task._stop && !chunk.finished) {
          throw const HttpException('分片不完整');
        }
        failures = 0;
      } on NetdiskException {
        rethrow;
      } catch (error) {
        if (task._stop) return;
        failures++;
        if (failures > 5) rethrow;
        await Future<void>.delayed(Duration(seconds: failures * 2));
      }
    }
  }

  Future<HttpClientResponse> _open(
      NdTask task, DirectLink link, int? from, int? to) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..idleTimeout = const Duration(seconds: 30)
      ..autoUncompress = false;
    task._clients.add(client);
    try {
      final request = await client.getUrl(Uri.parse(link.url));
      request.followRedirects = true;
      request.maxRedirects = 8;
      link.headers.forEach((key, value) {
        if (value.isNotEmpty) request.headers.set(key, value);
      });
      if (from != null) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$from-${to ?? ''}');
      }
      final response =
          await request.close().timeout(const Duration(seconds: 30));
      if (response.headers.contentType?.mimeType == 'text/html' &&
          !const ['.html', '.htm']
              .contains(p.extension(task.file.name).toLowerCase())) {
        throw NetdiskException('下载地址返回了网页，请验证登录状态后重试');
      }
      return response;
    } on TimeoutException {
      throw NetdiskException('连接下载服务器超时');
    } on SocketException catch (error) {
      if (task._stop) rethrow;
      throw NetdiskException('网络中断：${error.message}');
    }
  }

  Timer _speedTimer(NdTask task) {
    var last = task.received;
    return Timer.periodic(const Duration(seconds: 1), (_) {
      final now = task.received;
      task.speed = task.speed * 0.4 + (now - last) * 0.6;
      last = now;
      notifyListeners();
    });
  }

  Future<List<_Chunk>> _loadChunks(
      File meta, File part, int total, int threads) async {
    if (meta.existsSync() && part.existsSync()) {
      try {
        final json = jsonDecode(await meta.readAsString());
        if (json is Map && json['total'] == total && json['chunks'] is List) {
          final chunks = <_Chunk>[
            for (final c in json['chunks'] as List)
              _Chunk(c['s'] as int, c['e'] as int, c['d'] as int)
          ];
          final length = await part.length();
          var offset = 0;
          for (final c in chunks) {
            if (c.start != offset ||
                c.end < offset ||
                c.end >= total ||
                c.done < 0 ||
                c.done > c.end - offset + 1 ||
                (c.done > 0 && offset + c.done > length)) {
              throw const FormatException('断点记录与临时文件不一致');
            }
            offset = c.end + 1;
          }
          if (length <= total && offset == total) return chunks;
        }
      } catch (_) {}
    }
    // 新任务：清掉旧的残留。
    if (part.existsSync()) await part.delete();
    // 分片切小一些：快的连接下完自己那片会去领下一片，不会被慢连接拖住结尾。
    var size = total ~/ (threads * 6);
    if (size < _minChunk) size = _minChunk;
    final chunks = <_Chunk>[];
    for (var start = 0; start < total; start += size) {
      final end = start + size - 1 < total - 1 ? start + size - 1 : total - 1;
      chunks.add(_Chunk(start, end, 0));
    }
    await meta.writeAsString(jsonEncode({
      'total': total,
      'chunks': [for (final c in chunks) c.toJson()],
    }));
    return chunks;
  }

  Future<void> _saveChunks(File meta, List<_Chunk> chunks) async {
    try {
      final total = chunks.isEmpty ? 0 : chunks.last.end + 1;
      await meta.writeAsString(jsonEncode({
        'total': total,
        'chunks': [for (final c in chunks) c.toJson()],
      }));
    } catch (_) {}
  }

  static String _httpError(int code) {
    switch (code) {
      case 403:
        return '下载地址被拒绝（403），可能已过期，请重试';
      case 404:
        return '文件不存在（404）';
      case 412:
        return '下载被网盘拒绝（412），请重新登录后再试';
      case 429:
        return '下载太频繁了（429），等一会儿再试';
    }
    return '下载失败（HTTP $code）';
  }

  static String safeName(String name) {
    final cleaned =
        name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
    final safe = cleaned.replaceFirst(RegExp(r'[. ]+$'), '');
    if (safe.isEmpty) return '未命名';
    if (RegExp(r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)',
            caseSensitive: false)
        .hasMatch(safe)) {
      return '_$safe';
    }
    return safe;
  }

  Iterable<String> _paths(String path) =>
      [path, '$path.part', '$path.part.json'];

  bool _reserved(String path) {
    final names = _paths(path).map(p.canonicalize).toSet();
    return tasks.any((t) =>
        _paths(t.savePath).any((s) => names.contains(p.canonicalize(s))));
  }

  bool _available(String path) =>
      !_reserved(path) &&
      _paths(path).every((s) =>
          FileSystemEntity.typeSync(s, followLinks: false) ==
          FileSystemEntityType.notFound);

  String _unique(String path) {
    final dir = p.dirname(path);
    final base = p.basenameWithoutExtension(path);
    final ext = p.extension(path);
    for (var i = 1;; i++) {
      final candidate = p.join(dir, '$base ($i)$ext');
      if (_available(candidate)) return candidate;
    }
  }
}

class _SlowConnection implements Exception {
  const _SlowConnection();
}

/// 串行化对同一个文件句柄的写入。
class _Lock {
  Future<void> _last = Future<void>.value();

  Future<T> run<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _last = _last.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }
}

String formatBytes(num bytes) {
  if (bytes < 1024) return '${bytes.toInt()} B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unit]}';
}
