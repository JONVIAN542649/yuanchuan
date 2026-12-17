import 'dart:io';
import 'package:path/path.dart' as p;
import '../models/transfer_models.dart';
import 'identity_service.dart';
import 'platform_gateway.dart';

typedef RecentFile = ({String path, int size, DateTime time});

List<RecentFile> recentFiles(Iterable<RecentFile> items, DateTime now) {
  final files = <String, RecentFile>{};
  for (final item in items) {
    final age = now.difference(item.time);
    if (age.isNegative || age >= const Duration(hours: 1)) continue;
    final previous = files[item.path];
    if (previous == null || previous.time.isBefore(item.time)) {
      files[item.path] = item;
    }
  }
  return files.values.toList()..sort((a, b) => b.time.compareTo(a.time));
}

Future<List<RecentFile>> loadRecentFiles(
    PlatformGateway gateway, List<TransferRecord> records) async {
  final all = <RecentFile>[];
  final now = DateTime.now();
  for (final record in records) {
    final path = record.savePath;
    if (path != null &&
        record.direction == TransferDirection.receiving &&
        record.status == TransferStatus.completed &&
        now.difference(record.updatedAt) < const Duration(hours: 1)) {
      try {
        final canonical = await File(path).resolveSymbolicLinks();
        all.add((path: canonical, size: record.size, time: record.updatedAt));
      } catch (_) {}
    }
  }
  for (final entry in await gateway.recentDownloads()) {
    all.add((
      path: entry['path'] as String,
      size: entry['size'] as int,
      time: DateTime.fromMillisecondsSinceEpoch(entry['time'] as int)
    ));
  }

  return recentFiles(all, DateTime.now());
}

typedef RecentEntry = ({String id, String name, int size, DateTime time});

/// Names and ephemeral identifiers only. No client-supplied filesystem paths.
class RecentSelection {
  RecentSelection(Iterable<RecentFile> files)
      : _files = {
          for (final file in recentFiles(files, DateTime.now()))
            if (!FileSystemEntity.isLinkSync(file.path))
              randomId(): (
                path: _canonicalPath(file.path),
                size: file.size,
                time: file.time,
              ),
        };
  final Map<String, RecentFile> _files;

  static String _canonicalPath(String path) {
    try {
      final dir = Directory(p.dirname(path)).resolveSymbolicLinksSync();
      return p.join(dir, p.basename(path));
    } catch (_) {
      return p.normalize(path);
    }
  }

  List<Map<String, Object>> get entries => [
        for (final e in _files.entries)
          {
            'id': e.key,
            'name': p.basename(e.value.path),
            'size': e.value.size,
            'time': e.value.time.millisecondsSinceEpoch
          },
      ];

  Future<List<TransferItem>> resolve(List<String> ids) async {
    if (ids.isEmpty ||
        ids.length > _files.length ||
        ids.toSet().length != ids.length) {
      throw StateError('文件选择无效');
    }
    final items = <TransferItem>[];
    for (final id in ids) {
      final file = _files[id];
      if (file == null || recentFiles([file], DateTime.now()).isEmpty) {
        throw StateError('文件已过期，请刷新');
      }
      final local = File(file.path);
      if (await FileSystemEntity.isLink(file.path) ||
          !await local.exists() ||
          await local.length() != file.size ||
          await local.resolveSymbolicLinks() != p.normalize(file.path)) {
        throw StateError('文件已变动，请刷新');
      }
      final name = p.basename(file.path);
      items.add(TransferItem(
          id: randomId(),
          name: name,
          relativePath: name,
          size: file.size,
          path: file.path));
    }
    return items;
  }
}
