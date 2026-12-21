import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import '../models/chat_models.dart';
import '../models/transfer_models.dart';

/// Both the original receipt and the current file must still match.
class ReceivedCleanup {
  ReceivedCleanup(this.root, this.messages, this.records);
  final Directory root;
  final Iterable<ChatMessage> Function() messages;
  final Iterable<TransferRecord> Function() records;

  TransferRecord? receipt(ChatMessage m) {
    final path = m.filePath;
    if (path == null ||
        !p.isAbsolute(path) ||
        m.direction != ChatDirection.receive ||
        m.kind == ChatKind.text ||
        m.status != ChatStatus.received ||
        m.note != null ||
        !p.isWithin(root.path, path) ||
        p
            .split(p.relative(path, from: root.path))
            .any((s) => s.startsWith('.'))) {
      return null;
    }
    bool same(String? other) => other != null && p.equals(other, path);
    final refs = messages().where((v) => same(v.filePath));
    if (refs.length != 1 || !identical(refs.first, m)) return null;
    final history = records().where((r) => same(
        r.direction == TransferDirection.sending ? r.item?.path : r.savePath));
    if (history.length != 1) return null;
    final r = history.first;
    if (r.usedAsSource ||
        r.direction != TransferDirection.receiving ||
        r.status != TransferStatus.completed ||
        r.id != (m.transferId ?? m.id) ||
        r.deviceId != m.deviceId ||
        r.size != m.size ||
        r.sha256.length != 64) {
      return null;
    }
    return r;
  }

  bool _safePath(String path) {
    if (!p.equals(root.resolveSymbolicLinksSync(), root.path) ||
        !p.equals(File(path).resolveSymbolicLinksSync(), path)) {
      return false;
    }
    for (var part = path; p.isWithin(root.path, part); part = p.dirname(part)) {
      if (FileSystemEntity.isLinkSync(part)) return false;
    }
    return FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.file;
  }

  Future<bool> remove(ChatMessage m) async {
    try {
      final r = receipt(m);
      if (r == null || !_safePath(m.filePath!)) return false;
      final file = File(m.filePath!);
      final before = file.statSync();
      if (before.size != r.size ||
          (await sha256.bind(file.openRead()).first).toString() != r.sha256) {
        return false;
      }
      final after = file.statSync();
      if (receipt(m)?.sha256 != r.sha256 ||
          !_safePath(file.path) ||
          after.size != before.size ||
          before.modified != after.modified ||
          before.changed != after.changed) {
        return false;
      }
      file.deleteSync();
      return true;
    } on FileSystemException {
      return false;
    }
  }
}
