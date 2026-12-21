import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat_models.dart';
import '../models/transfer_models.dart';
import 'identity_service.dart';
import 'transfer_manager.dart';

part 'favorite_sync.dart';

/// 聊天存储：按设备分会话，本地持久化，并把传输引擎的状态
/// 实时映射到消息上（发送/接收/进度/失败）。
///
/// 发送侧：聊天层自行构造 TransferItem（id = 消息 id），因此收发两端的
/// 消息 id 与传输 id 一致，天然对齐。
/// 接收侧：挂到 TransferManager 的通知上，为启动之后新出现的接收记录
/// 创建消息（历史记录只作基线，避免每次启动都重复建消息）。
class ChatStore extends ChangeNotifier {
  ChatStore({required this.transferManager});

  static const _prefix = 'local_file_drop.chat.';
  static const _deviceListKey = 'local_file_drop.chat.devices';

  final TransferManager transferManager;
  final Map<String, List<ChatMessage>> _byDevice = {};
  Iterable<ChatMessage> get allMessages => _byDevice.values.expand((items) => items);
  final Set<String> _seenTransferIds = {};
  Timer? _saveTimer;
  Future<void> _pendingSave = Future.value();
  final Set<String> _dirtyDevices = {};
  void Function(String deviceId, ChatMessage message)? onIncoming;
  void Function()? onFavoritesChanged;

  /// 有新消息（或进度变化）的设备，用于导航角标。
  final Set<String> devicesWithUnread = {};

  /// 某台设备里收到、还没打开过的文件数。
  int unopenedCount(String deviceId) =>
      (_byDevice[deviceId] ?? const <ChatMessage>[])
          .where((message) => message.unopened)
          .length;

  /// 所有有备注的消息（收藏夹），新的在前。
  List<ChatMessage> get notedMessages {
    final all = [
      for (final messages in _byDevice.values)
        for (final message in messages)
          if ((message.note ?? '').isNotEmpty) message,
    ]..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return all;
  }

  ChatMessage? messageById(String id) => _byId(id);

  // ───── 收藏夹文件夹 ─────
  static const _foldersKey = 'local_file_drop.fav.folders';
  static const _folderMapKey = 'local_file_drop.fav.map';
  final _sync = _FavoriteVersions();
  final List<String> _folders = [];
  final Map<String, String> _folderOf = {};

  // ───── T42/T43 新功能：按设备单独设置聊天背景 ─────
  static const _backgroundMapKey = 'local_file_drop.chat.background';
  final Map<String, String> _backgroundOf = {};

  /// 当前这台设备聊天页的背景图路径；null = 用默认背景。
  String? backgroundOf(String deviceId) => _backgroundOf[deviceId];

  /// 设置（或清除，path 传 null）某台设备的聊天背景。
  Future<void> setBackground(String deviceId, String? path) async {
    if (path == null) {
      _backgroundOf.remove(deviceId);
    } else {
      _backgroundOf[deviceId] = path;
    }
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_backgroundMapKey, jsonEncode(_backgroundOf));
    notifyListeners();
  }

  void _loadBackgrounds(SharedPreferences preferences) {
    _backgroundOf.clear();
    final raw = preferences.getString(_backgroundMapKey);
    if (raw == null) return;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      for (final entry in map.entries) {
        if (entry.value is String) _backgroundOf[entry.key] = entry.value as String;
      }
    } catch (_) {}
  }

  List<String> get favoriteFolders => List.unmodifiable(_folders);

  /// 收藏所在文件夹；null = 未分类。
  String? folderOf(String messageId) => _folderOf[messageId];

  Future<void> _loadFavorites(SharedPreferences preferences) async {
    _folders
      ..clear()
      ..addAll(preferences.getStringList(_foldersKey) ?? const []);
    _folderOf.clear();
    final raw = preferences.getString(_folderMapKey);
    if (raw != null) {
      try {
        (jsonDecode(raw) as Map<String, dynamic>).forEach((key, value) {
          if (value is String && _folders.contains(value)) _folderOf[key] = value;
        });
      } catch (_) {}
    }
    _sync.load(this,preferences);
  }

  Future<void> _saveFavorites() {
    _pendingSave = _pendingSave.then((_) async {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setStringList(_foldersKey, List.of(_folders));
      await preferences.setString(_folderMapKey, jsonEncode(_folderOf));
      await preferences.setString(_FavoriteVersions.key, jsonEncode(_sync.data));
    }).catchError((Object error) {
      debugPrint('收藏夹保存失败：$error');
    });
    return _pendingSave;
  }

  void _persistSyncedFavorites() {
    unawaited(flush());
    unawaited(_saveFavorites());
    notifyListeners();
  }

  /// 新建文件夹；重名返回 false。
  bool createFolder(String name) {
    final value = name.trim();
    if (value.isEmpty || _folders.contains(value)) return false;
    _folders.add(value);
    _sync.touchFolders(this);
    unawaited(_saveFavorites());
    onFavoritesChanged?.call();
    notifyListeners();
    return true;
  }

  void reorderFolder(int from, int to) {
    if (from == to || from < 0 || to < 0 ||
        from >= _folders.length || to >= _folders.length) {
      return;
    }
    _folders.insert(to, _folders.removeAt(from));
    _sync.touchFolders(this);
    unawaited(_saveFavorites());
    onFavoritesChanged?.call();
    notifyListeners();
  }

  bool renameFolder(String from, String to) {
    final value = to.trim();
    final index = _folders.indexOf(from);
    if (index < 0 || value.isEmpty || _folders.contains(value)) return false;
    _folders[index] = value;
    for(final e in _folderOf.entries){
      if(e.value == from) _sync.touchNote(this,e.key);
    }
    _folderOf.updateAll((key, folder) => folder == from ? value : folder);
    _sync.touchFolders(this,from);
    unawaited(_saveFavorites());
    onFavoritesChanged?.call();
    notifyListeners();
    return true;
  }

  /// 删除文件夹：里面的收藏回到“未分类”，不会被删掉。
  void deleteFolder(String name) {
    if (!_folders.remove(name)) return;
    for(final e in _folderOf.entries){
      if(e.value == name) _sync.touchNote(this,e.key);
    }
    _folderOf.removeWhere((key, folder) => folder == name);
    _sync.touchFolders(this,name);
    unawaited(_saveFavorites());
    onFavoritesChanged?.call();
    notifyListeners();
  }

  void moveToFolder(String messageId, String? folder) {
    _sync.touchNote(this,messageId);
    if (folder == null || !_folders.contains(folder)) {
      _folderOf.remove(messageId);
    } else {
      _folderOf[messageId] = folder;
    }
    unawaited(_saveFavorites());
    onFavoritesChanged?.call();
    notifyListeners();
  }

  /// 写/改/删备注。空字符串 = 删除备注（同时移出收藏夹）。
Future<void> favoriteReply(String id,String text)async{
 final key='any-$id';
 if(_byId(key)==null){
 await _append(ChatMessage(id:key,deviceId:'any-local',direction:ChatDirection.receive,kind:ChatKind.text,timestamp:DateTime.now(),textContent:text,size:utf8.encode(text).length,status:ChatStatus.received));
 }
 setNote(key,'Any');
 }

  void setNote(String messageId, String? note) {
    final message = _byId(messageId);
    if (message == null) return;
    final value = note?.trim() ?? '';
    // 文件选择器报告的大小可能不准，优先保留已校验的实际字节数。
    final verified = transferManager.records.where((record) =>
        record.id == messageId && record.deviceId == message.deviceId &&
        record.status == TransferStatus.completed).firstOrNull;
    _replace(value.isEmpty
        ? message.copyWith(clearNote: true)
        : message.copyWith(note: value, size: verified?.size));
    if (value.isEmpty) _folderOf.remove(messageId);
    _sync.touchNote(this,messageId);
    unawaited(_saveFavorites());
    _scheduleSave();
    onFavoritesChanged?.call();
    notifyListeners();
  }

  /// 所有还没“用过”的收到的文件 / 图片（按设备，旧的在前）。
  List<ChatMessage> unusedOf(String deviceId) =>
      (_byDevice[deviceId] ?? const <ChatMessage>[])
          .where((message) => message.unopened)
          .toList();

  /// 一次标记多条为已用。
  void markUsed(Iterable<String> messageIds) {
    var changed = false;
    for (final id in messageIds) {
      final message = _byId(id);
      if (message == null || message.opened) continue;
      _replace(message.copyWith(opened: true));
      changed = true;
    }
    if (!changed) return;
    _scheduleSave();
    notifyListeners();
  }

  /// 某个本地文件被用过了（复制、拖出、粘贴走）：对应的收到消息都标已用。
  void markUsedByPaths(Iterable<String> paths) {
    final wanted = {for (final path in paths) path.toLowerCase()};
    if (wanted.isEmpty) return;
    final ids = [
      for (final messages in _byDevice.values)
        for (final message in messages)
          if (message.unopened &&
              wanted.contains((message.filePath ?? '').toLowerCase()))
            message.id,
    ];
    markUsed(ids);
  }

  /// 打开过文件/图片后清掉“未查看”标记。
  void markFileOpened(String messageId) {
    final message = _byId(messageId);
    if (message == null || message.opened) return;
    _replace(message.copyWith(opened: true));
    _scheduleSave();
    notifyListeners();
  }

  List<ChatMessage> messagesOf(String deviceId) =>
      List.unmodifiable(_byDevice[deviceId] ?? const []);

  Iterable<String> get deviceIds => _byDevice.keys;

  Future<void> load() async {
    final preferences = await SharedPreferences.getInstance();
    // 每个会话本身就是一个键。旧版另存的设备列表可能被覆盖，或在退出时未写完。
    for (final key in preferences.getKeys()) {
      if (!key.startsWith(_prefix) || key == _deviceListKey) continue;
      final deviceId = key.substring(_prefix.length);
      try {
        final raw = preferences.getString(key);
        if (raw == null) continue;
        final list = jsonDecode(raw) as List<dynamic>;
        final messages = <ChatMessage>[];
        for (final value in list) {
          try {
            final message = ChatMessage.fromJson(value as Map<String, dynamic>);
            if (message.deviceId == deviceId) messages.add(message);
          } on Object {
            // 跳过单条损坏的记录，保留其余消息。
          }
        }
        if (messages.isEmpty) continue;
        _byDevice[deviceId] = messages;
        for (final message in messages) {
          final transferId = message.transferId;
          if (transferId != null) _seenTransferIds.add(transferId);
        }
      } catch (_) {
        // 单个会话损坏不影响其他会话。
      }
    }
    await _loadFavorites(preferences);
    _loadBackgrounds(preferences);
    // 引擎里已存在的历史传输记录只作基线，不再生成消息。
    for (final record in transferManager.records) {
      _seenTransferIds.add(record.id);
    }
    transferManager.addListener(_onTransfersChanged);
  }

  /// 发送文字：id 与传输记录一致，两端消息天然对齐。
  Future<ChatMessage> sendText(
    DiscoveredDevice device,
    String text, {
    String? source,
  }) async {
    final bytes = utf8.encode(text);
    final now = DateTime.now();
    final message = ChatMessage(
      id: randomId(),
      deviceId: device.device.id,
      direction: ChatDirection.send,
      kind: ChatKind.text,
      timestamp: now,
      textContent: text,
      size: bytes.length,
      transferId: null,
      status: ChatStatus.transferring,
      source: source,
    );
    final item = TransferItem(
      id: message.id,
      name: '文字消息 · ${text.runes.length} 字',
      relativePath: '文字消息/${now.millisecondsSinceEpoch}.txt',
      size: bytes.length,
      data: Uint8List.fromList(bytes),
    );
    await _append(message);
    unawaited(
        transferManager.sendItems([item], device).catchError((Object error) {
      _markFailed(message.id, '$error');
    }));
    return message;
  }

  /// 发送文件 / 图片：每个文件一条消息。
  Future<List<ChatMessage>> sendFiles(
    DiscoveredDevice device,
    List<TransferItem> items, {
    String? source,
  }) async {
    final messages = <ChatMessage>[];
    for (final item in items) {
      final message = ChatMessage(
        id: item.id,
        deviceId: device.device.id,
        direction: ChatDirection.send,
        kind: chatKindIsImage(item.name) ? ChatKind.image : ChatKind.file,
        timestamp: DateTime.now(),
        fileName: item.name,
        // 手机选的文件没有本地路径，只有 content:// 地址：也记下来，
        // 自己这边才能显示图片、点开文件。
        filePath: item.path ?? item.uri,
        size: item.size,
        status: ChatStatus.transferring,
        source: source,
      );
      messages.add(message);
      await _append(message);
    }
    unawaited(
        transferManager.sendItems(items, device).catchError((Object error) {
      for (final message in messages) {
        _markFailed(message.id, '$error');
      }
    }));
    return messages;
  }

  /// 只在真的清掉了红点时才通知：聊天页在监听回调里会调用这里，
  /// 无条件通知会形成“通知 → 刷新 → 清红点 → 通知”的死循环（点聊天就卡死）。
  void markOpened(String deviceId) {
    if (devicesWithUnread.remove(deviceId)) notifyListeners();
  }

  void clearConversation(String deviceId) {
    final removed = _byDevice.remove(deviceId);
    devicesWithUnread.remove(deviceId);
    if (removed != null) {
      final before = _folderOf.length;
      for (final message in removed) {
        _folderOf.remove(message.id);
      }
      if (before != _folderOf.length) unawaited(_saveFavorites());
    }
    _dirtyDevices.add(deviceId);
    _scheduleSave();
    notifyListeners();
  }

  void _markFailed(String messageId, String error) {
    final message = _byId(messageId);
    if (message == null || message.finalized) return;
    _replace(message.copyWith(status: ChatStatus.failed, error: error));
    _scheduleSave();
    notifyListeners();
  }

  ChatMessage? _byId(String messageId) {
    for (final messages in _byDevice.values) {
      for (final message in messages) {
        if (message.id == messageId) return message;
      }
    }
    return null;
  }

  void _onTransfersChanged() {
    var changed = false;
    for (final record in transferManager.records) {
      if (!_seenTransferIds.add(record.id)) continue;
      if (record.direction != TransferDirection.receiving) continue;
      // 接收侧：启动后新出现的记录 → 生成消息（自动接收，无需确认）。
      final message = ChatMessage(
        id: record.id,
        deviceId: record.deviceId,
        direction: ChatDirection.receive,
        kind: record.isTextRecord
            ? ChatKind.text
            : (chatKindIsImage(record.name) ? ChatKind.image : ChatKind.file),
        timestamp: record.createdAt,
        textContent: record.textContent,
        fileName: record.isTextRecord ? null : record.name,
        filePath: record.savePath,
        size: record.size,
        transferId: record.id,
        status: record.status == TransferStatus.completed
            ? ChatStatus.received
            : ChatStatus.transferring,
        error: record.error,
      );
      _byDevice.putIfAbsent(record.deviceId, () => []);
      _byDevice[record.deviceId]!.add(message);
      _dirtyDevices.add(record.deviceId);
      devicesWithUnread.add(record.deviceId);
      changed = true;
      onIncoming?.call(record.deviceId, message);
    }
    // 既有消息的进度/终态同步。
    for (final record in transferManager.records) {
      final message = _byId(record.id);
      if (message == null) continue;
      // 已补齐的收藏不能再被历史记录中的旧路径或失败状态覆盖。
      if (message.note != null && !record.active &&
          (message.status == ChatStatus.received || message.status == ChatStatus.sent)) {
        continue;
      }
      final updated = _statusFor(record);
      if (updated == null) continue;
      // 发送方：消息里本来就是本机源文件路径；对端回传的 savePath 是
      // 对方设备上的路径（手机的 /storage/...），写进来电脑就找不到文件，
      // 图片显示成文件卡片、点开提示“不存在”。所以只有接收方才采用 savePath。
      final receiving = record.direction == TransferDirection.receiving;
      final next = message.copyWith(
        size: message.note != null && record.status == TransferStatus.completed
            ? record.size : null,
        textContent: record.textContent ?? message.textContent,
        filePath: receiving
            ? (record.savePath ?? message.filePath)
            : (message.filePath ?? record.item?.path ?? record.item?.uri),
        status: updated,
        error: record.error,
        clearError: record.error == null,
      );
      // 没有实际变化就不算改动：避免每次进度刷新都整页重建、反复写盘。
      if (next.status == message.status &&
          next.size == message.size &&
          next.error == message.error &&
          next.filePath == message.filePath &&
          next.textContent == message.textContent) {
        continue;
      }
      _replace(next);
      changed = true;
    }
    if (changed) {
      _scheduleSave();
      notifyListeners();
    }
  }

  ChatStatus? _statusFor(TransferRecord record) {
    switch (record.status) {
      case TransferStatus.hashing:
      case TransferStatus.waiting:
      case TransferStatus.connecting:
      case TransferStatus.transferring:
      case TransferStatus.verifying:
        return ChatStatus.transferring;
      case TransferStatus.completed:
        return record.direction == TransferDirection.sending
            ? ChatStatus.sent
            : ChatStatus.received;
      case TransferStatus.failed:
        return ChatStatus.failed;
      case TransferStatus.cancelled:
        return ChatStatus.cancelled;
      case TransferStatus.paused:
        return null; // 暂停保持 transferring 展示，进度条停住即可。
    }
  }

  void _replace(ChatMessage updated) {
    final messages = _byDevice[updated.deviceId];
    if (messages == null) return;
    final index = messages.indexWhere((item) => item.id == updated.id);
    if (index < 0) return;
    messages[index] = updated;
    _dirtyDevices.add(updated.deviceId);
  }

  Future<void> _append(ChatMessage message) async {
    _byDevice.putIfAbsent(message.deviceId, () => []);
    _byDevice[message.deviceId]!.add(message);
    _seenTransferIds.add(message.id);
    _dirtyDevices.add(message.deviceId);
    _scheduleSave();
    notifyListeners();
  }

  void _scheduleSave() {
    _saveTimer ??= Timer(const Duration(milliseconds: 600), () {
      _saveTimer = null;
      unawaited(flush());
    });
  }

  /// 退出或切到后台时等待前一次写入，再保存这期间的新变更。
  Future<void> flush() {
    _saveTimer?.cancel();
    _saveTimer = null;
    _pendingSave = _pendingSave.then((_) async {
      if (_dirtyDevices.isEmpty) return;
      final devices = _dirtyDevices.toList();
      _dirtyDevices.clear();
      try {
        await _save(devices);
      } catch (error) {
        _dirtyDevices.addAll(devices);
        debugPrint('聊天记录保存失败：$error');
      }
    });
    return _pendingSave;
  }

  Future<void> _save(List<String> devices) async {
    final preferences = await SharedPreferences.getInstance();
    for (final deviceId in devices) {
      final messages = _byDevice[deviceId] ?? const <ChatMessage>[];
      // 超出条数上限时只裁掉旧的普通消息，收藏（有备注）的永远保留。
      final List<ChatMessage> trimmed;
      if (messages.length > chatMaxMessagesPerDevice) {
        final cut = messages.length - chatMaxMessagesPerDevice;
        trimmed = [
          for (var i = 0; i < messages.length; i++)
            if (i >= cut || (messages[i].note ?? '').isNotEmpty) messages[i],
        ];
      } else {
        trimmed = messages;
      }
      final encoded = [
        for (final message in trimmed) _persistable(message).toJson(),
      ];
      final saved = messages.isEmpty
          ? await preferences.remove('$_prefix$deviceId')
          : await preferences.setString('$_prefix$deviceId', jsonEncode(encoded));
      if (!saved) throw StateError('存储不可用');
    }
  }

  /// 持久化裁剪：文字超长截断，保留未完成消息的状态。
  ChatMessage _persistable(ChatMessage message) {
    var text = message.textContent;
    if (message.note == null && text != null && text.length > chatPersistTextLimit) {
      text = '${text.substring(0, chatPersistTextLimit)}\n…（超长已截断）';
    }
    // 发送中的消息照原样保存：传输记录本身会持久化并在启动后自动续传，
    // 不再一重启就判失败。
    return message.copyWith(textContent: text);
  }

  @override
  void dispose() {
    transferManager.removeListener(_onTransfersChanged);
    unawaited(flush());
    super.dispose();
  }
}
