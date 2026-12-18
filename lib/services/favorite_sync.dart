part of 'chat_store.dart';

// Each note and folder carries its own revision. Null values are tombstones,
// so reconnecting an offline peer cannot undo a removal.
class _FavoriteVersions {
  static const key = 'local_file_drop.fav.revisions.v1';
  final notes = <String, String>{};
  final folders = <String, String>{};
  int clock = 0;
  Map<String, dynamic> get data => {'notes': notes, 'folders': folders};

  String stamp(ChatStore store) {
    final now = DateTime.now().microsecondsSinceEpoch;
    clock = now > clock ? now : clock + 1;
    return '${clock.toString().padLeft(18, '0')}:${store.transferManager.identity.id}';
  }

  void observe(String rev) {
    final n = int.tryParse(rev.split(':').first) ?? 0;
    if (n > clock) clock = n;
  }

  void load(ChatStore store, SharedPreferences preferences) {
    try {
      final raw = jsonDecode(preferences.getString(key) ?? '{}') as Map;
      for (final pair in [('notes', notes), ('folders', folders)]) {
        final values = raw[pair.$1];
        if (values is Map) {
          for (final e in values.entries) {
            if (e.value is String) {
              pair.$2[e.key as String] = e.value as String;
              observe(e.value as String);
            }
          }
        }
      }
    } catch (_) {}
    final initial = '000000000000000000:${store.transferManager.identity.id}';
    for (final m in store.notedMessages) {
      notes.putIfAbsent(m.id, () => initial);
    }
    for (final name in store._folders) {
      folders.putIfAbsent(name, () => initial);
    }
  }

  void touchNote(ChatStore store, String id) {
    notes[id] = stamp(store);
  }

  void touchFolders(ChatStore store, [String? removed]) {
    final rev = stamp(store);
    if (removed != null) folders[removed] = rev;
    for (final name in store._folders) {
      folders[name] = rev;
    }
  }
}

extension FavoriteSync on ChatStore {
  List<ChatMessage> _syncScopeMessages(String peer) {
    final devices = transferManager.deviceStore.devices;
    if (devices.length == 1 && devices.first.id == peer) {
      return [
        for (final list in _byDevice.values) ...list,
      ];
    }
    final isPaired = devices.any((d) => d.id == peer);
    if (!isPaired) {
      return _byDevice[peer] ?? const <ChatMessage>[];
    }
    final knownIds = {for (final d in devices) d.id};
    final result = <ChatMessage>[
      ...?_byDevice[peer],
    ];
    for (final entry in _byDevice.entries) {
      if (entry.key == peer || knownIds.contains(entry.key)) continue;
      for (final m in entry.value) {
        if ((m.note ?? '').isNotEmpty || _sync.notes.containsKey(m.id)) {
          result.add(m);
        }
      }
    }
    return result;
  }

  bool _isSyncableFavorite(String peer, ChatMessage m) {
    if (m.deviceId == peer) return true;
    final devices = transferManager.deviceStore.devices;
    if (devices.length == 1 && devices.first.id == peer) return true;
    final isPaired = devices.any((d) => d.id == peer);
    return isPaired && transferManager.deviceStore.byId(m.deviceId) == null;
  }

  ChatMessage? favoriteMessage(String peer, String id) {
    final m = _byId(id);
    return m != null &&
            _isSyncableFavorite(peer, m) &&
            (m.note ?? '').isNotEmpty
        ? m
        : null;
  }

  Future<void> attachFavorite(
      String peer, String id, TransferRecord record) async {
    final m = favoriteMessage(peer, id);
    if (m == null || record.status != TransferStatus.completed) return;
    _replace(m.copyWith(
        filePath: record.savePath,
        textContent: record.textContent,
        size: record.size,
        clearError: true,
        status: m.direction == ChatDirection.send
            ? ChatStatus.sent
            : ChatStatus.received));
    _persistSyncedFavorites();
    await flush();
  }

  Map<String, dynamic> favoritesFor(String peer) {
    final messages = _syncScopeMessages(peer);
    final names = {
      for (final m in messages)
        if (_folderOf[m.id] != null) _folderOf[m.id]!
    };
    final single = transferManager.deviceStore.devices.length <= 1;
    return {
      // 仅描述这个会话中的收藏，正文和本机路径不进入索引。
      'items': {
        for (final m in messages)
          if ((m.note ?? '').isNotEmpty)
            m.id: [
              m.kind.name,
              m.fileName,
              m.size,
              m.timestamp.millisecondsSinceEpoch
            ],
      },
      'notes': {
        for (final m in messages)
          if (_sync.notes.containsKey(m.id))
            m.id: [_sync.notes[m.id], m.note, _folderOf[m.id]]
      },
      'folders': {
        for (final e in _sync.folders.entries)
          if (single || names.contains(e.key))
            e.key: [e.value, _folders.indexOf(e.key)]
      },
    };
  }

  void mergeFavorites(String peer, Map<String, dynamic> incoming) {
    final messages = {
      for (final m in _syncScopeMessages(peer)) m.id: m
    };
    final notes = incoming['notes'], folders = incoming['folders'];
    if (notes is! Map || folders is! Map) return;
    bool newer(dynamic v, String? old) {
      if (v is! String ||
          v.length > 160 ||
          !RegExp(r'^\d{18}:.+').hasMatch(v)) {
        return false;
      }
      if (old != null && v.compareTo(old) <= 0) return false;
      _sync.observe(v);
      return true;
    }

    var changed = false;
    // 旧版按聊天记录裁剪，另一端可能只剩文件夹或旧版本号。
    // 只有完整、未删除且不落后的收藏索引才能补建消息。
    final items = incoming['items'];
    if (items is Map) {
      for (final e in items.entries) {
        final id = e.key, item = e.value, v = notes[id];
        if (id is! String ||
            !RegExp(r'^[A-Za-z0-9_-]{8,64}$').hasMatch(id) ||
            _byId(id) != null ||
            item is! List ||
            item.length != 4 ||
            item[2] is! int ||
            item[2] < 0 ||
            item[3] is! int ||
            item[3] < 0 ||
            item[3] > 8640000000000000 ||
            v is! List ||
            v.length != 3 ||
            v[1] is! String ||
            (v[1] as String).trim().isEmpty ||
            !newer(v[0], null)) {
          continue;
        }
        final old = _sync.notes[id];
        if (old != null && old.compareTo(v[0] as String) > 0) continue;
        final kind =
            ChatKind.values.where((k) => k.name == item[0]).firstOrNull;
        if (kind == null ||
            (kind == ChatKind.text
                ? item[1] != null
                : item[1] is! String || (item[1] as String).isEmpty)) {
          continue;
        }
        final m = ChatMessage(
          id: id,
          deviceId: peer,
          direction: ChatDirection.receive,
          kind: kind,
          fileName: item[1] as String?,
          size: item[2] as int,
          timestamp: DateTime.fromMillisecondsSinceEpoch(item[3] as int),
          opened: true,
        );
        (_byDevice[peer] ??= []).add(m);
        messages[id] = m;
        _seenTransferIds.add(id);
        _sync.notes.remove(id);
      }
    }
    final ranks = {for (var i = 0; i < _folders.length; i++) _folders[i]: i};
    final multiple = transferManager.deviceStore.devices.length > 1;
    final shared = {
      for (final e in notes.entries)
        if (messages.containsKey(e.key) &&
            e.value is List &&
            (e.value as List).length == 3)
          e.value[2]
    };
    for (final e in folders.entries) {
      final name = e.key, v = e.value;
      if (name is! String ||
          name.isEmpty ||
          v is! List ||
          v.length != 2 ||
          v[1] is! int) {
        continue;
      }
      if (multiple && (!shared.contains(name) || ranks.containsKey(name))) {
        continue;
      }
      if (v[0] is! String) continue;
      if (!newer(v[0], _sync.folders[name]) &&
          !(v[0] == _sync.folders[name] &&
              !ranks.containsKey(name) &&
              v[1] >= 0)) {
        continue;
      }
      _sync.folders[name] = v[0] as String;
      if ((v[1] as int) < 0) {
        ranks.remove(name);
        _folderOf.removeWhere((_, folder) => folder == name);
      } else {
        ranks[name] = v[1] as int;
      }
      changed = true;
    }
    if (changed) {
      _folders
        ..clear()
        ..addAll(ranks.keys)
        ..sort((a, b) {
          final order = ranks[a]!.compareTo(ranks[b]!);
          return order == 0 ? a.compareTo(b) : order;
        });
    }
    for (final e in notes.entries) {
      final m = messages[e.key], v = e.value;
      if (m == null ||
          v is! List ||
          v.length != 3 ||
          (v[1] != null && v[1] is! String)) {
        continue;
      }
      if (v[1] is String && (v[1] as String).trim().isEmpty) continue;
      if (!newer(v[0], _sync.notes[m.id])) {
        if (v[0] == _sync.notes[m.id] &&
            m.note == v[1] &&
            m.note != null &&
            !_folderOf.containsKey(m.id) &&
            ranks.containsKey(v[2])) {
          _folderOf[m.id] = v[2] as String;
          changed = true;
        }
        continue;
      }
      final note = v[1] as String?;
      _sync.notes[m.id] = v[0] as String;
      _replace(
          note == null ? m.copyWith(clearNote: true) : m.copyWith(note: note));
      if (note != null && ranks.containsKey(v[2])) {
        _folderOf[m.id] = v[2] as String;
      } else {
        _folderOf.remove(m.id);
      }
      changed = true;
    }
    if (!changed) return;
    _persistSyncedFavorites();
  }
}
