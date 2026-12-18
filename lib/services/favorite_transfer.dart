part of 'transfer_manager.dart';

// 用现有分块、续传、接收确认和 SHA-256 校验。补传有独立的断点 ID，
// 不写入普通传输历史，也不触发新聊天、未读或自动复制。
class _FavoriteTransfer extends TransferManager {
  _FavoriteTransfer(TransferManager owner, SecureChannel channel)
      : super(
          identity: owner.identity,
          gateway: owner.gateway,
          deviceStore: owner.deviceStore,
          endpointFor: owner.endpointFor,
          authorize: owner.authorize,
          readTimeout: owner.readTimeout,
          authorizeOffer: null,
        );

  @override
  void _upsert(TransferRecord record, {bool notify = true}) {
    _records
      ..clear()
      ..add(record);
  }
}

extension _FavoriteExchange on TransferManager {
  String _bodyId(String sender, String id) =>
      sha256.convert(utf8.encode('favorite/$sender/$id')).toString();

  Future<bool> _available(ChatMessage m) async {
    if (m.kind == ChatKind.text) {
      final text = m.textContent;
      return text != null && !text.endsWith('\n…（超长已截断）');
    }
    final path = m.filePath;
    if (path == null || path.isEmpty) return false;
    try {
      if (path.startsWith('content://')) {
        final probe = TransferItem(
            id: m.id,
            name: m.fileName!,
            relativePath: m.fileName!,
            size: m.size,
            uri: path);
        return (await gateway.readChunk(probe, 0, 1)).isNotEmpty || m.size == 0;
      }
      return await File(path).length() == m.size;
    } catch (_) {
      return false;
    }
  }

  Future<List<String>> _missing(String peer, Map<String, dynamic> page) async {
    final items = page['items'];
    final missing = <String>[];
    if (items is! Map || favoriteMessage == null) return missing;
    for (final id in items.keys.cast<String>()) {
      final m = favoriteMessage!(peer, id);
      if (m != null && !await _available(m)) missing.add(id);
    }
    return missing;
  }

  Future<void> _serveBodies(SecureChannel channel) async {
    final peer = channel.peerId;
    final request = await channel.read(timeout: _idleConnectionTimeout);
    if (request.type != 'favoriteNeed') throw const FormatException();
    for (final id in (request.header['ids'] as List).cast<String>().toSet()) {
      final m = favoriteMessage!(peer, id);
      final transfer = _FavoriteTransfer(this, channel);
      if (m == null ||
          !await _available(m) ||
          _records.any((r) => r.id == id && r.active)) {
        await channel.sendJson('favoritePending');
        continue;
      }
      final path = m.filePath;
      final uri = path?.startsWith('content://') ?? false;
      final name = m.fileName ?? 'text.txt';
      final item = TransferItem(
          id: _bodyId(identity.id, id),
          name: name,
          relativePath: name,
          size: m.size,
          path: uri ? null : path,
          uri: uri ? path : null,
          data: m.kind == ChatKind.text ? utf8.encode(m.textContent!) : null);
      final String hash;
      final int actualSize;
      try {
        final result = await gateway.hashItem(item);
        final original =
            _records.where((r) => r.id == id && r.deviceId == peer).firstOrNull;
        if ((original != null &&
                original.sha256.isNotEmpty &&
                original.sha256 != result.hash) ||
            favoriteMessage!(peer, id) == null) {
          throw const FormatException();
        }
        hash = result.hash;
        actualSize = result.size;
      } catch (_) {
        await channel.sendJson('favoritePending');
        continue;
      }
      final offerItem = actualSize == item.size
          ? item
          : TransferItem(
              id: item.id,
              name: item.name,
              relativePath: item.relativePath,
              size: actualSize,
              path: item.path,
              uri: item.uri,
              data: item.data,
            );
      transfer._upsert(TransferRecord(
          id: offerItem.id,
          deviceId: peer,
          deviceName: channel.peerName,
          name: name,
          relativePath: name,
          size: offerItem.size,
          sha256: hash,
          direction: TransferDirection.sending,
          status: TransferStatus.waiting,
          createdAt: DateTime.now(),
          updatedAt: DateTime.now()));
      try {
        await transfer._sendFileOnChannel(
            offerItem.id, _TransferControl(), offerItem, channel);
      } on _PeerRefusedException {
        // 对方保留待同步状态。
      }
    }
  }

  Future<bool> _pullBodies(SecureChannel channel) async {
    final peer = channel.peerId;
    final ids = await _missing(peer, readFavorites!(peer));
    await channel.sendJson('favoriteNeed', {'ids': ids});
    var complete = true;
    for (final id in ids) {
      final reply = await channel.read(timeout: _idleConnectionTimeout);
      if (reply.type == 'favoritePending') {
        complete = false;
        continue;
      }
      final m = favoriteMessage!(peer, id);
      final offer = reply.header;
      if (m == null ||
          reply.type != 'offer' ||
          offer['id'] != _bodyId(peer, id) ||
          offer['size'] is! int ||
          (offer['size'] as int) < 0 ||
          offer['kind'] != (m.kind == ChatKind.text ? 'text' : 'file') ||
          _records.any((r) => r.id == id && r.active)) {
        throw const FormatException('收藏补传信息不匹配');
      }
      final original =
          _records.where((r) => r.id == id && r.deviceId == peer).firstOrNull;
      if (original != null &&
          original.sha256.isNotEmpty &&
          original.sha256 != offer['sha256']) {
        throw const FormatException('收藏文件与原传输校验值不一致');
      }
      final transfer = _FavoriteTransfer(this, channel);
      final name = p.windows.basename(m.fileName ?? 'text.txt');
      await transfer._receiveFile(channel, {
        ...offer,
        'name': name,
        'relativePath': '收藏/${_bodyId(peer, id)}/$name'
      });
      final record = transfer._records.singleOrNull;
      if (record == null || record.status != TransferStatus.completed) {
        complete = false;
        continue;
      }
      await attachFavorite!(peer, id, record);
    }
    return complete;
  }
}
