import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data' show BytesBuilder;

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/chat_models.dart';
import '../models/transfer_models.dart';
import 'any_session_store.dart';
import 'connection_path.dart';
import 'any_remote.dart';
import 'crypto_pool.dart';
import 'device_store.dart';
import 'discovery_service.dart';
import 'identity_service.dart';
import 'platform_gateway.dart';
import 'safe_path.dart';
import 'recent_files.dart';
import 'secure_channel.dart';
import 'speed_monitor.dart';
import 'transfer_history_store.dart';

part 'favorite_transfer.dart';

/// 流水线窗口深度：发送端最多同时在途的分块数，接收端仍逐块回执。
/// 对端为旧版本时通过 offer/accept 协商自动退回逐块确认（深度 1）。
const sendWindowDepth = 8;

/// 发送端并行加密块数（isolate 池并行度）与接收端解密预读深度。
const cryptoDepth = 4;
const decryptDepth = 3;

/// 连接失败重试的退避序列（秒）；连续失败超过 [maxConnectAttempts] 次后
/// 停止自动重试，设备恢复后可点“继续”。
const _retryBackoffSeconds = [2, 3, 5, 8, 15, 30];
const maxConnectAttempts = 8;

/// 传输中单次读取的空闲超时：等分块确认/等下一帧超过该时长按断线处理，
/// 进入既有的退避重连与断点续传流程，不再永远卡在“传输中”。
const defaultReadTimeout = Duration(seconds: 45);

/// 两个文件之间连接空闲（如发送端在算下一个大文件的哈希）的超时。
const _idleConnectionTimeout = Duration(minutes: 10);

enum _SendOutcome {
  /// 接收端校验通过，连接流上干净，可直接接力下一个文件。
  completed,

  /// 哈希不一致被拒收；连接流上同样干净，可接力下一个文件。
  verifyFailed,

  /// 接收端请求暂停；本端关闭连接，后续文件重新建连。
  remotePaused,

  /// 接收端请求取消；本端关闭连接，后续文件重新建连。
  remoteCancelled,

  /// 连接中断；接收端已保留断点，重连后继续。
  connectionLost,
}

/// 接收端明确拒绝（接收前询问被点了“拒绝”）。
class _PeerRefusedException implements Exception {
  const _PeerRefusedException(this.message);
  final String message;

  @override
  String toString() => message;
}

class TransferManager extends ChangeNotifier {
  TransferManager({
    required this.identity,
    required this.gateway,
    required this.deviceStore,
    required this.endpointFor,
    required this.authorize,
    this.onBackgroundMessage,
    this.relayDial,
    this.onSenderChannelOpened,
    this.authorizeOffer,
    this.onPeerAvatar,
    this.onRemoteOtp,
    this.onLanContact,
    this.readFavorites,
    this.applyFavorites,
    this.readSchedule,
    this.onAnyTask,
    this.onPhoneRpc,
    this.applySchedule,
    this.assistantHistory,
    this.readMemory,
    this.applyMemory,
    this.applyCompositeClipboard,
    this.favoriteMessage,
    this.attachFavorite,
    this.allowRecent,
    this.sendRecent,
    this.readTimeout = defaultReadTimeout,
    TransferHistoryStore? historyStore,
  }) : historyStore = historyStore ?? TransferHistoryStore();

  final Map<String,dynamic> Function(String peer)? readFavorites;
  final void Function(String peer, Map<String,dynamic> data)? applyFavorites;
  final ChatMessage? Function(String peer, String id)? favoriteMessage;
  final Future<void> Function(String peer, String id, TransferRecord record)? attachFavorite;
  bool get _supportsBodies => favoriteMessage != null && attachFavorite != null;
  final _syncing = <String>{};

  /// 课表插件：读本机课表载荷 / 合并对端载荷。两者都为 null 表示本端没装课表。
  final Future<void> Function(SecureChannel,Map<String,dynamic>)? onAnyTask;
  final Future<Map<String, dynamic>> Function(
      String peerId, Map<String, dynamic> req)? onPhoneRpc;
  final Map<String, dynamic> Function(String peer)? readSchedule;
  final Future<void> Function(String peer, Map<String, dynamic> data)?
      applySchedule;
  final _syncingSchedule = <String>{};
  final Map<String, dynamic> Function(String peer)? readMemory;
  final Future<int> Function(String peer, Map<String, dynamic> data)?
      applyMemory;

  /// 远端（手机）图文多选复制：电脑端组装 CF_HTML + 纯文本写入剪贴板。
  final Future<String> Function(String peer, List<Map<String, dynamic>> segments)?
      applyCompositeClipboard;
  final AnySessionStore? assistantHistory;
  final _historyBusy=<String>{};
  final _historySent=<String,String>{};
  final _syncingMemory = <String>{};
  final void Function(DiscoveredDevice peer)? onLanContact;
  final Future<bool> Function(TrustedDevice peer)? allowRecent;
  final Future<void> Function(DiscoveredDevice peer, List<TransferItem> files)? sendRecent;
  final DeviceIdentity identity;
  final PlatformGateway gateway;
  final DeviceStore deviceStore;
  final DiscoveredDevice? Function(String deviceId) endpointFor;
  final Future<bool> Function(HelloMessage hello) authorize;
  final void Function(String message)? onBackgroundMessage;

  /// 跨网回落：按对端设备 id 经中继拨号；null 表示不启用中继。
  final Future<Socket?> Function(String peerId)? relayDial;

  /// 测试钩子：发送端每建立一条新的加密连接时回调一次。
  final void Function()? onSenderChannelOpened;

  /// 接收前询问（Quick Share 精华）：每个新会话的首个 offer 回调一次，
  /// 返回 false 时对端收到 refused 并停止本批；60 秒内同设备免重复询问。
  final Future<bool> Function(IncomingOffer offer)? authorizeOffer;

  /// 手机要远程桌面的一次性口令：电脑端向 Apollo 申请后回给手机。
  final Future<({String? otp, String? passphrase, String? error, int? fps, int? width, int? height})> Function(
      String deviceId, String deviceName)? onRemoteOtp;

  /// 对方单独推送头像时回调（PNG base64；空字符串表示对方清除了头像）。
  final void Function(String deviceId, String avatar)? onPeerAvatar;

  /// 可注入的历史存储（测试可指向临时目录）。
  final TransferHistoryStore historyStore;

  /// 传输中读取空闲超时（测试可调小）。
  final Duration readTimeout;

  final List<TransferRecord> _records = [];
  final Map<String, _TransferControl> _controls = {};
  final Set<String> _activeReceiving = {};
  final Set<String> _activeDestinations = {};
  final Map<String, TransferThroughput> _throughput = {};
  // 接收确认的会话记忆：同一设备 60 秒内免重复询问/拒绝。
  final Map<String, DateTime> _consentCache = {};
  final Map<String, DateTime> _denyCache = {};
  DateTime _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);
  ServerSocket? _server;
  bool _loading = false;

  /// 按目标设备记忆最近成功的直连/中继路径，供竞速优先。
  final Map<String, ConnectionPathMemory> _pathMemory = {};

  String? lastConnectionLabel(String deviceId) =>
      switch (_pathMemory[deviceId]?.lastSuccess) {
        TransferPathKind.direct => '上次直连',
        TransferPathKind.relay => '上次中继',
        null => null,
      };

  List<TransferRecord> get records => List.unmodifiable(_records);
  int? get serverPort => _server?.port;

  /// 该传输当前瞬时速率（字节/秒）；样本不足或无增长时为 null。
  int? speedOf(String id) => _throughput[id]?.bytesPerSecond();

  /// 正在传输的任务数与总速率（SHAREit/Feem 式的整批速度感）。
  int get activeTransferring => _records
      .where((record) => record.status == TransferStatus.transferring)
      .length;

  int get totalSpeed {
    var total = 0;
    for (final record in _records) {
      if (record.status != TransferStatus.transferring) continue;
      total += _throughput[record.id]?.bytesPerSecond() ?? 0;
    }
    return total;
  }

  Future<void> start({int port = transferPort}) async {
    if (_server != null) return;
    await _loadHistory();
    // 刚关掉又马上打开时，旧进程（或系统）可能还占着这个端口几秒，
    // 以前直接报“应用启动失败”。现在：重试几次，实在不行先用随机端口启动
    // （配对 / 发现服务会广播实际端口，照样能连）。
    ServerSocket? server;
    for (var attempt = 0; attempt < 6 && server == null; attempt++) {
      try {
        server = await ServerSocket.bind(InternetAddress.anyIPv4, port,
            shared: Platform.isAndroid);
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
    server ??= await ServerSocket.bind(InternetAddress.anyIPv4, 0);
    _server = server;
    _server!.listen(
      (socket) => unawaited(_handleConnection(socket)),
      onError: (Object error) => debugPrint('接收服务错误：$error'),
    );
  }

  Future<void> sendItems(
      List<TransferItem> items, DiscoveredDevice device) async {
    final queue = <String>[];
    final sources=items.map((item)=>item.path).whereType<String>().map(p.canonicalize).toSet();
    for (var i=0;i<_records.length;i++) {
      final r=_records[i];
      if(r.direction==TransferDirection.receiving && r.savePath!=null &&
          sources.contains(p.canonicalize(r.savePath!))) {
        _records[i]=r.revised(usedAsSource:true);
      }
    }
    for (final item in items) {
      final safePath = safeRelativePath(item.relativePath);
      final now = DateTime.now();
      final record = TransferRecord(
        id: item.id,
        deviceId: device.device.id,
        deviceName: device.device.name,
        name: item.name,
        relativePath: safePath,
        size: item.size,
        direction: TransferDirection.sending,
        status: TransferStatus.waiting,
        createdAt: now,
        updatedAt: now,
        item: TransferItem(
          id: item.id,
          name: item.name,
          relativePath: safePath,
          size: item.size,
          path: item.path,
          uri: item.uri,
          data: item.data,
        ),
        isText: item.isText,
      );
      _upsert(record);
      queue.add(record.id);
    }
    await _sendQueue(queue);
  }

  /// 发送任意长度文字：UTF-8 后沿用加密分块协议，不经过单条 JSON，
  /// 因此不会受消息体大小限制；接收端在内存中还原文字。
  Future<void> sendText(String text, DiscoveredDevice device) async {
    if (text.isEmpty) return;
    final data = Uint8List.fromList(utf8.encode(text));
    final now = DateTime.now();
    final item = TransferItem(
      id: randomId(),
      name: '文字消息 · ${text.runes.length} 字',
      relativePath: '文字消息/${now.millisecondsSinceEpoch}.txt',
      size: data.length,
      data: data,
    );
    await sendItems([item], device);
  }

  Future<void> resume(String id) async {
    final control = _controls[id];
    if (control != null) return;
    final index = _records.indexWhere((item) => item.id == id);
    if (index < 0) return;
    final record = _records[index];
    if (record.direction != TransferDirection.sending || record.item == null) {
      return;
    }
    // 旧版本可能因源文件尺寸报小只发了前半段；续传前清空哈希强制重算，
    // 以真实字节数覆盖 size，避免再次缩水（接收端会因元数据不符从头重收）。
    if (record.sha256.isNotEmpty) {
      _records[index] = record.revised(sha256: '');
    }
    unawaited(_sendQueue([id]));
  }

  Future<void> pause(String id) async {
    final control = _controls[id];
    if (control == null) return;
    control.pauseRequested = true;
    final record = _records.firstWhere((item) => item.id == id);
    _upsert(record.revised(status: TransferStatus.paused));
    // 发送方向：由发送循环检测到标志后串行发出 pause（避免并发写 socket）。
  }

  Future<void> cancel(String id) async {
    final control = _controls[id];
    if (control == null) return;
    control.cancelRequested = true;
    final record = _records.firstWhere((item) => item.id == id);
    _upsert(record.revised(status: TransferStatus.cancelled));
    // cancel 指令由收发循环串行发出（对端据此删除半截文件）。这里不再立刻拆连接：
    // 接收端现在把“拆连”视为断线并保留断点，抢先拆连会让取消变成“可续传”。
    // 仅当循环 5 秒内仍未收尾（半开连接等极端情况）才强制拆连兜底。
    unawaited(Future<void>.delayed(const Duration(seconds: 5), () {
      if (!identical(_controls[id], control)) return;
      final channel = control.channel;
      if (channel == null) return;
      try {
        channel.socket.destroy();
      } catch (_) {}
      unawaited(_closeChannel(channel));
    }));
  }

  Future<void> clearFinishedHistory() async {
    _records.removeWhere((record) => !record.active);
    historyStore.scheduleSave(_records);
    await historyStore.flush();
    notifyListeners();
  }

  /// 发送一批文件。
  ///
  /// 对标 LocalSend 的精华：同一目标设备的整批文件共用一条加密连接
  /// 逐个接力；旧实现每个文件都重新握手，小文件多时握手开销占比过高。
  /// 单个文件网络中断只重连该文件，已完成与未开始的部分不受影响；
  /// 接收端暂停/取消后流上无法对账，下一个文件重新建连。
  Future<void> _sendQueue(List<String> ids) async {
    var refused = false;
    SecureChannel? channel;
    for (final id in ids) {
      if (_controls.containsKey(id)) continue;
      if (refused) {
        // 对端已拒绝：本批剩余文件直接标记取消，不再逐个询问。
        _upsert(_records.firstWhere((entry) => entry.id == id).revised(
              status: TransferStatus.cancelled,
              error: '对端已拒绝接收，本批已停止',
            ));
        continue;
      }
      final control = _TransferControl();
      _controls[id] = control;
      try {
        var record = _records.firstWhere((entry) => entry.id == id);
        var item = record.item!;
        // 哈希与建连并行：大文件哈希不再串行挡在 10 秒直连超时前面。
        Future<({String hash, int size})>? hashFuture;
        if (record.sha256.isEmpty) {
          _upsert(
              record.revised(status: TransferStatus.hashing, clearError: true));
          hashFuture = gateway.hashItem(item);
        }
        // 发送期间持有源文件句柄，避免流水线高频分块反复 open/close。
        await gateway.holdItemHandle(item);

        var settled = false;
        var connectAttempts = 0;
        while (
            !settled && !control.pauseRequested && !control.cancelRequested) {
          record = _records.firstWhere((entry) => entry.id == id);
          if (channel == null) {
            _upsert(record.revised(
                status: TransferStatus.connecting, clearError: true));
            try {
              // 建连与哈希并行：过期局域网地址不再串行挡住整段哈希。
              final connectFuture = _openSenderChannel(record.deviceId);
              // 先挂上错误处理：等哈希期间建连若先失败（如握手被拒），
              // 不能变成未处理的异步错误；下面 await 时仍会照常抛出。
              unawaited(connectFuture.then((_) {}, onError: (_) {}));
              if (hashFuture != null &&
                  _records.firstWhere((entry) => entry.id == id).sha256.isEmpty) {
                final result = await hashFuture;
                hashFuture = null;
                record = _records.firstWhere((entry) => entry.id == id);
                if (result.size != item.size) {
                  item = TransferItem(
                    id: item.id,
                    name: item.name,
                    relativePath: item.relativePath,
                    size: result.size,
                    path: item.path,
                    uri: item.uri,
                    data: item.data,
                  );
                }
                _upsert(record.revised(
                  size: item.size,
                  sha256: result.hash,
                  item: item,
                ));
              }
              final opened = await connectFuture;
              if (opened == null) {
                // 对方不在线：不算失败，排队等它上线后自动送达。
                _upsert(_records.firstWhere((entry) => entry.id == id).revised(
                      status: TransferStatus.waiting,
                      error: '等对方上线后自动送达',
                    ));
                await Future<void>.delayed(const Duration(seconds: 3));
                continue;
              }
              channel = opened;
              connectAttempts = 0;
              onSenderChannelOpened?.call();
            } catch (error) {
              if (error is! SocketException && error is! TimeoutException) {
                rethrow;
              }
              if (error is HandshakeRejectedException) {
                // 对端明确拒绝/密钥不符：重试不会好转，立即失败并给出原因。
                throw StateError('无法建立加密连接：${error.message}');
              }
              connectAttempts++;
              // 连不上一般就是对方离线/换网：一直排队重试，不再判失败。
              // 退避封顶 30 秒，对方一上线就送达。
              _upsert(_records.firstWhere((entry) => entry.id == id).revised(
                    status: TransferStatus.waiting,
                    error: '等对方上线后自动送达',
                  ));
              await Future<void>.delayed(Duration(
                  seconds: _retryBackoffSeconds[min(
                      connectAttempts - 1, _retryBackoffSeconds.length - 1)]));
              continue;
            }
          } else if (hashFuture != null &&
              _records.firstWhere((entry) => entry.id == id).sha256.isEmpty) {
            // 连接已有、哈希尚未完成（极少见）：补齐 offer 所需摘要。
            final result = await hashFuture;
            hashFuture = null;
            record = _records.firstWhere((entry) => entry.id == id);
            if (result.size != item.size) {
              item = TransferItem(
                id: item.id,
                name: item.name,
                relativePath: item.relativePath,
                size: result.size,
                path: item.path,
                uri: item.uri,
                data: item.data,
              );
            }
            _upsert(record.revised(
              size: item.size,
              sha256: result.hash,
              item: item,
            ));
          }
          try {
            final outcome = await _sendFileOnChannel(id, control, item, channel,
                onFirstAck: () => connectAttempts = 0);
            switch (outcome) {
              case _SendOutcome.completed:
              case _SendOutcome.verifyFailed:
                // 流上没有遗留数据，连接直接留给下一个文件接力。
                settled = true;
                break;
              case _SendOutcome.remotePaused:
                _upsert(_records.firstWhere((entry) => entry.id == id).revised(
                      status: TransferStatus.paused,
                    ));
                settled = true;
                await _closeChannel(channel);
                channel = null;
                break;
              case _SendOutcome.remoteCancelled:
                _upsert(_records.firstWhere((entry) => entry.id == id).revised(
                      status: TransferStatus.cancelled,
                    ));
                settled = true;
                await _closeChannel(channel);
                channel = null;
                break;
              case _SendOutcome.connectionLost:
                // 断点保留在接收端，重连后从 accept 的 offset 继续。
                connectAttempts++;
                if (connectAttempts >= maxConnectAttempts) {
                  throw StateError('连续 $connectAttempts 次连接中断，'
                      '已停止自动重试；设备恢复后点“继续”可续传');
                }
                await _closeChannel(channel);
                channel = null;
                _upsert(_records.firstWhere((entry) => entry.id == id).revised(
                      status: TransferStatus.waiting,
                      error: '连接中断，正在自动重试',
                    ));
                await Future<void>.delayed(Duration(
                    seconds: _retryBackoffSeconds[min(connectAttempts - 1,
                        _retryBackoffSeconds.length - 1)]));
                break;
            }
          } on _PeerRefusedException {
            // 对端明确拒绝：当前文件失败，本批剩余全部取消并终止。
            rethrow;
          } on SocketException catch (error) {
            await _closeChannel(channel);
            channel = null;
            if (control.pauseRequested) {
              _upsert(_records.firstWhere((entry) => entry.id == id).revised(
                    status: TransferStatus.paused,
                  ));
              settled = true;
            } else if (control.cancelRequested) {
              _upsert(_records.firstWhere((entry) => entry.id == id).revised(
                    status: TransferStatus.cancelled,
                  ));
              settled = true;
            } else {
              connectAttempts++;
              if (connectAttempts >= maxConnectAttempts) {
                throw StateError('连续 $connectAttempts 次连接失败，'
                    '已停止自动重试；设备恢复后点“继续”可续传');
              }
              _upsert(_records.firstWhere((entry) => entry.id == id).revised(
                    status: TransferStatus.waiting,
                    error: '$error；将自动重试',
                  ));
              await Future<void>.delayed(Duration(
                  seconds: _retryBackoffSeconds[min(
                      connectAttempts - 1, _retryBackoffSeconds.length - 1)]));
            }
          }
        }
      } on _PeerRefusedException catch (error) {
        refused = true;
        _upsert(_records.firstWhere((entry) => entry.id == id).revised(
              status: TransferStatus.failed,
              error: '$error',
            ));
      } catch (error) {
        _upsert(_records.firstWhere((entry) => entry.id == id).revised(
              status: TransferStatus.failed,
              error: '$error',
            ));
      } finally {
        final index = _records.indexWhere((entry) => entry.id == id);
        if (index >= 0 && _records[index].item != null) {
          unawaited(gateway.releaseItemHandles(_records[index].item!));
        }
        if (identical(_controls[id], control)) _controls.remove(id);
        onBackgroundMessage?.call('等待传输');
      }
    }
    await _closeChannel(channel);
    onBackgroundMessage?.call('等待传输');
  }

  /// 在发送循环里发出暂停/取消，保证与分块帧串行写入。
  Future<void> _signalStopIfNeeded(
    _TransferControl control,
    SecureChannel channel,
  ) async {
    if (!control.cancelRequested && !control.pauseRequested) return;
    final cancel = control.cancelRequested;
    if (!control.stopSignalled) {
      control.stopSignalled = true;
      try {
        await channel.flushSocket();
        await channel.sendJson(cancel ? 'cancel' : 'pause');
        await _drainUntilStopAck(channel);
      } catch (_) {}
    }
    throw SocketException(cancel ? '用户取消' : '用户暂停');
  }

  /// 发出暂停/取消后先不拆连接：读掉流水线里迟到的 chunkAck，直到对端回执
  ///（cancel / paused）或 3 秒超时。过早关闭会让接收端回写 ack 时触发 RST，
  /// Windows 会丢弃尚未读取的 cancel 帧，接收端就会误判为断线。
  Future<void> _drainUntilStopAck(SecureChannel channel) async {
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (true) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) return;
      final message = await channel.read(timeout: remaining);
      switch (message.type) {
        case 'cancel':
        case 'pause':
        case 'paused':
        case 'error':
        case 'verified':
        case 'verifyFailed':
          return;
      }
    }
  }

  /// 直连与中继并行竞速；记住该设备最近成功路径。
  Future<SecureChannel?> _openSenderChannel(String deviceId, {bool directOnly = false}) async {
    final endpoint = endpointFor(deviceId);
    final trusted = endpoint?.device ?? deviceStore.byId(deviceId);
    final memory = _pathMemory.putIfAbsent(deviceId, ConnectionPathMemory.new);
    // 能连上但握手被拒（密钥变化/未配对等）与“设备不在线”要区分：
    // 前者需要报错，后者才进入“等待设备上线”。
    HandshakeRejectedException? rejection;
    final canDirect =
        endpoint != null && endpoint.host.isNotEmpty && endpoint.port > 0;
    final canRelay = !directOnly && relayDial != null && trusted != null;

    if (!canDirect && !canRelay) return null;

    Future<SecureChannel?> dialDirect() async {
      final directEndpoint = endpoint;
      if (directEndpoint == null ||
          directEndpoint.host.isEmpty ||
          directEndpoint.port <= 0) {
        return null;
      }
      Socket? socket;
      try {
        socket = await Socket.connect(
          directEndpoint.host,
          directEndpoint.port,
          timeout: directRaceTimeout,
        );
        return await SecureChannel.connect(
          socket,
          identity: identity,
          expectedDeviceId: directEndpoint.device.id,
          expectedPublicKey: base64Decode(directEndpoint.device.publicKey),
          handshakeTimeout: const Duration(seconds: 8),
        );
      } catch (error) {
        if (error is HandshakeRejectedException) rejection = error;
        try {
          await socket?.close();
        } catch (_) {}
        return null;
      }
    }

    Future<SecureChannel?> dialRelay() async {
      final dial = relayDial;
      final peer = trusted;
      if (dial == null || peer == null) return null;
      Socket? relaySocket;
      try {
        relaySocket = await dial(deviceId);
        if (relaySocket == null) return null;
        return await SecureChannel.connect(
          relaySocket,
          identity: identity,
          expectedDeviceId: peer.id,
          expectedPublicKey: base64Decode(peer.publicKey),
          handshakeTimeout: const Duration(seconds: 8),
        );
      } catch (error) {
        if (error is HandshakeRejectedException) rejection = error;
        try {
          await relaySocket?.close();
        } catch (_) {}
        return null;
      }
    }

    SecureChannel? opened;
    if (canDirect && canRelay) {
      final raced = await memory.race<SecureChannel>(
        direct: dialDirect,
        relay: dialRelay,
        onLose: (loser) => unawaited(_closeChannel(loser)),
      );
      opened = raced?.value;
    } else if (canDirect) {
      opened = await dialDirect();
      if (opened != null) memory.remember(TransferPathKind.direct);
    } else {
      opened = await dialRelay();
      if (opened != null) memory.remember(TransferPathKind.relay);
    }
    final rejected = rejection;
    if (opened == null && rejected != null) throw rejected;
    return opened;
  }

  /// 在已建立的加密连接上发送单个文件。
  ///
  /// 流水线：一次发出最多 [sendWindowDepth] 个分块而无需等逐块确认；
  /// 接收端通过 accept 回传 `pipeline` 表示支持，旧版本接收端不回传时
  /// 自动退回逐块确认（深度 1），保证与旧版互通。
  /// [onFirstAck] 在本文件收到第一个分块确认时回调（连接择优的进度信号）。
  Future<_SendOutcome> _sendFileOnChannel(
    String id,
    _TransferControl control,
    TransferItem item,
    SecureChannel channel, {
    void Function()? onFirstAck,
  }) async {
    var firstAck = true;
    control.channel = channel;
    try {
      await channel.sendJson('offer', {
        'listenPort': serverPort,
        'id': item.id,
        'name': item.name,
        'relativePath': item.relativePath,
        'size': item.size,
        'sha256': _records.firstWhere((entry) => entry.id == id).sha256,
        'kind': item.isText ? 'text' : 'file',
        'pipeline': sendWindowDepth,
      });
      final accepted = await channel.read().timeout(
            const Duration(seconds: 120),
            onTimeout: () => throw const SocketException('等待接收端响应超时'),
          );
      if (accepted.type == 'refused') {
        throw _PeerRefusedException(
            accepted.header['message'] as String? ?? '对方未接收');
      }
      if (accepted.type == 'error') {
        throw StateError(accepted.header['message'] as String? ?? '接收失败');
      }
      if (accepted.type != 'accept') {
        throw const SocketException('接收端响应无效');
      }
      var ackedOffset = (accepted.header['offset'] as num).toInt();
      if (ackedOffset < 0 || ackedOffset > item.size) {
        throw const SocketException('续传位置无效');
      }
      final negotiated = (accepted.header['pipeline'] as num?)?.toInt() ?? 1;
      final windowBytes = transferChunkSize *
          (negotiated < 1
              ? 1
              : (negotiated > sendWindowDepth ? sendWindowDepth : negotiated));
      var sentOffset = ackedOffset;
      // 加密流水线：最多 cryptoDepth 块同时在池里并行加密，按序落 socket。
      final cryptoQueue = <Future<Uint8List>>[];
      var record = _records.firstWhere((entry) => entry.id == id);
      _upsert(record.revised(
        status: TransferStatus.transferring,
        bytesTransferred: ackedOffset,
        clearError: true,
      ));
      onBackgroundMessage?.call('正在传输 ${item.name}');

      while (ackedOffset < item.size || cryptoQueue.isNotEmpty) {
        if (control.cancelRequested || control.pauseRequested) {
          // 流水线可能已超前发出多块：停止时不再等剩余 ack，立刻发指令。
          cryptoQueue.clear();
          await _signalStopIfNeeded(control, channel);
        }
        // 读盘 + 提交加密（不等待加密完成），保持 cryptoDepth 块并行加密。
        while (cryptoQueue.length < cryptoDepth &&
            sentOffset - ackedOffset < windowBytes &&
            sentOffset < item.size &&
            !control.pauseRequested &&
            !control.cancelRequested) {
          final length = item.size - sentOffset > transferChunkSize
              ? transferChunkSize
              : item.size - sentOffset;
          final chunk = await gateway.readChunk(item, sentOffset, length);
          if (chunk.isEmpty || chunk.length < length) {
            // 源文件变短（被移动/修改）时立即失败，不能用短块凑出“完成”。
            throw StateError('源文件在传输时发生变化，已中止以保证原文件完整');
          }
          final plain = buildPlainFrame({
            'type': 'chunk',
            'id': item.id,
            'offset': sentOffset,
          }, chunk);
          final future = SecureChannel.cryptoPool.encryptFrame(plain, channel.keyBytes);
          cryptoQueue.add(future);
          sentOffset += chunk.length;
        }
        if (cryptoQueue.isNotEmpty) {
          // 发出最早一块：加密在池里并行，这里只等它的结果。
          final frame = await cryptoQueue.removeAt(0);
          if (control.cancelRequested || control.pauseRequested) {
            cryptoQueue.clear();
            await _signalStopIfNeeded(control, channel);
          }
          // 窗口未满时不 flush，避免每块一次刷盘把吞吐钉在 RTT。
          await channel.sendRawFrame(frame);
        }
        // 窗口打满，或（已到文件尾且加密队列全部发出）才等确认；
        // 队列未清空前不得等 ack：接收端预读可能在等还没发出的帧。
        if (sentOffset - ackedOffset >= windowBytes ||
            (cryptoQueue.isEmpty && sentOffset >= item.size)) {
          if (control.cancelRequested || control.pauseRequested) {
            cryptoQueue.clear();
            await _signalStopIfNeeded(control, channel);
          }
          await channel.flushSocket();
          final acknowledgement = await channel.read(timeout: readTimeout);
          if (acknowledgement.type == 'pause' ||
              acknowledgement.type == 'paused') {
            return _SendOutcome.remotePaused;
          }
          if (acknowledgement.type == 'cancel') {
            return _SendOutcome.remoteCancelled;
          }
          if (acknowledgement.type == 'error') {
            throw StateError(
                acknowledgement.header['message'] as String? ?? '接收失败');
          }
          if (acknowledgement.type != 'chunkAck') {
            throw StateError('接收端分块确认无效');
          }
          final acknowledged =
              (acknowledgement.header['offset'] as num?)?.toInt() ?? -1;
          if (acknowledged <= ackedOffset || acknowledged > sentOffset) {
            throw StateError('接收端分块确认无效');
          }
          if (firstAck) {
            // 有真实进度：重置连续失败计数（择优逻辑的进度信号）。
            firstAck = false;
            onFirstAck?.call();
          }
          ackedOffset = acknowledged;
          record = _records.firstWhere((entry) => entry.id == id);
          _upsertProgress(record.revised(
            status: TransferStatus.transferring,
            bytesTransferred: ackedOffset,
          ));
        }
      }
      await _signalStopIfNeeded(control, channel);
      await channel.sendJson('end', {'id': item.id});
      final result = await channel.read(timeout: readTimeout);
      if (result.type == 'verified') {
        _upsert(_records.firstWhere((entry) => entry.id == id).revised(
              status: TransferStatus.completed,
              bytesTransferred: item.size,
              savePath: result.header['savePath'] as String?,
              clearError: true,
            ));
        return _SendOutcome.completed;
      }
      if (result.type == 'verifyFailed') {
        _upsert(_records.firstWhere((entry) => entry.id == id).revised(
              status: TransferStatus.failed,
              bytesTransferred: 0,
              error: '哈希校验不一致，已保留原文件，可重新发送',
            ));
        return _SendOutcome.verifyFailed;
      }
      if (result.type == 'pause' || result.type == 'paused') {
        return _SendOutcome.remotePaused;
      }
      if (result.type == 'cancel') {
        return _SendOutcome.remoteCancelled;
      }
      if (result.type == 'error') {
        throw StateError(result.header['message'] as String? ?? '接收失败');
      }
      throw StateError(result.header['message'] as String? ?? '传输未完成');
    } on SocketException {
      // 流水线可能已多发出若干块：暂停/取消指令必须尽量送达，否则接收端会卡在等 end。
      // 已由 _signalStopIfNeeded 发过（并等过回执）时不再重复发送。
      if (!control.stopSignalled) {
        if (control.cancelRequested) {
          try {
            await channel.sendJson('cancel');
          } catch (_) {}
        } else if (control.pauseRequested) {
          try {
            await channel.sendJson('pause');
          } catch (_) {}
        }
      }
      rethrow;
    } finally {
      control.channel = null;
    }
  }

  /// 中继桥接进来的入站连接与本地 ServerSocket 走同一套握手与接收流程。
  Future<void> handleIncomingSocket(Socket socket) {
    return _handleConnection(socket, fromRelay: true);
  }

  Future<void> _handleConnection(Socket socket, {bool fromRelay = false}) async {
    SecureChannel? channel;
    try {
      channel = await SecureChannel.accept(
        socket,
        identity: identity,
        authorize: authorize,
      );
      while (true) {
        final message = await channel.read(timeout: _idleConnectionTimeout);
        final trusted = deviceStore.byId(channel.peerId);
        final privatePeer = !fromRelay && isPrivateLan(socket.remoteAddress) &&
            trusted != null && trusted.publicKey == base64Encode(channel.peerPublicKey);
        final port = message.header['listenPort'];
        final peer = privatePeer && port is int && port > 0 && port <= 65535
            ? DiscoveredDevice(device: trusted, host: socket.remoteAddress.address,
                port: port, lastSeen: DateTime.now()) : null;
        if (peer != null) onLanContact?.call(peer);
        switch (message.type) {
          case 'favoritesV1':
            if(peer==null || readFavorites==null || applyFavorites==null) return;
            final id = channel.peerId;
            if (!_syncing.add(id)) return;
            try {
              final local = readFavorites!(id);
              final bodies = _supportsBodies && message.header['bodies'] == true;
              if (message.header['digest'] == _favoriteDigest(local) &&
                  message.header['missing'] != true &&
                  (await _missing(id, local)).isEmpty) {
                await channel.sendJson('favoritesEqual');
                return;
              }
              await channel.sendJson('favoritesPage', {...local, 'bodies': bodies});
              final remote = await channel.read(timeout: readTimeout);
              if (remote.type != 'favoritesPage') return;
              applyFavorites!(id, remote.header);
              var complete = true;
              if (bodies) {
                await _serveBodies(channel);
                complete = await _pullBodies(channel);
              }
              await channel.sendJson('favoritesDone', {'complete': complete});
            } finally {
              _syncing.remove(id);
            }
            return;
          case 'anyStreamReplay':
            if (!privatePeer ||
                trusted.platform.toLowerCase() != 'android' ||
                !Platform.isWindows) {
              return;
            }
            await _serveStreams(channel, message.header);
            return;
          case 'anyTaskResume':
            if (!privatePeer || onAnyTask == null) return;
            await resumeAnyTask(
              channel,
              message.header,
              remoteTurns[(channel.peerId, message.header['turnId'])],
            );
            return;
          case 'anyTask':
            if(!privatePeer||onAnyTask==null)return;
            await onAnyTask!(channel,message.header);
            return;
          case 'phoneRpcV1':
            if (!privatePeer || onPhoneRpc == null) {
              await channel.sendJson('phoneRpcReply', {
                'ok': false,
                'code': 'UNAVAILABLE',
                'message': '对端未启用手机 RPC 服务',
              });
              return;
            }
            final res = await onPhoneRpc!(channel.peerId, message.header);
            await channel.sendJson('phoneRpcReply', res);
            return;
          case 'scheduleV1':
            // 课表插件：与收藏同一套「先对摘要、不同则互换整份」的握手，
            // 但载荷只含课表，不碰凭据、保险箱、收藏。
            if (peer == null || readSchedule == null || applySchedule == null) {
              await channel.sendJson('scheduleUnsupported');
              return;
            }
            final localSchedule = readSchedule!(channel.peerId);
            final remoteRevision =
                message.header['revision'] is String
                    ? message.header['revision'] as String
                    : '';
            final remoteCourses = message.header['courses'];
            final remotePayload = <String, dynamic>{
              'revision': remoteRevision,
              'digest': message.header['digest'],
              'cleared': message.header['cleared'] == true,
              'courses': remoteCourses is List ? remoteCourses : const [],
              for(final key in ['semester','practices','exams','grades','inferredStartMonday']) if(message.header.containsKey(key))key:message.header[key],
            };
            if (message.header['digest'] == localSchedule['digest']) {
              // 内容相同：让课表存储记下该对端已同步（不触发任何覆盖提示）。
              await applySchedule!(channel.peerId, remotePayload);
              await channel.sendJson('scheduleEqual');
              return;
            }
            // 先把对端的推过来，再把本地（可能已被合并成更新的一份）回过去。
            await applySchedule!(channel.peerId, remotePayload);
            await channel.sendJson('schedulePage', readSchedule!(channel.peerId));
            final ack = await channel.read(timeout: const Duration(seconds: 10));
            if (ack.type == 'schedulePage') {
              await applySchedule!(channel.peerId, ack.header);
              await channel.sendJson('scheduleDone');
            }
            return;
          case 'workIndexV1':
            final history=assistantHistory;
            final active=message.header['active'];
            if(!privatePeer||trusted.platform.toLowerCase()!="android"||!Platform.isWindows||history==null||active is! String||!active.startsWith('work-'))return;
            final known=history.sessionById(active)?.messages.map((m)=>m.id).toList()??<String>[];
            await _sendDocument(channel,{'known':known});
            final update=await _readDocument(channel);
            final seen=(update['known'] as List).cast<String>().toSet();
            final changed=await history.mergeWork(update,active);
            await _sendDocument(channel,{...history.workPayload(active,known:message.header['uploadOnly']==true?known.toSet():seen),'changed':changed});
            return;
          case 'assistantHistoryV1':
            final history=assistantHistory;
            if(!privatePeer||history==null)return;
            if(message.header['digest']==history.historyDigest){
              await channel.sendJson('historyEqual');
              return;
            }
            await channel.sendJson('historyReady');
            await _receiveHistory(channel,history);
            await _sendHistory(channel,history);
            return;
          case 'memoryV1':
            if (peer == null || readMemory == null || applyMemory == null) {
              await channel.sendJson('memoryUnsupported');
              return;
            }
            final localMem = readMemory!(channel.peerId);
            if (message.header['digest'] == localMem['digest']) {
              await channel.sendJson('memoryEqual');
              return;
            }
            await applyMemory!(channel.peerId, message.header);
            await channel.sendJson('memoryPage', readMemory!(channel.peerId));
            final memAck =
                await channel.read(timeout: const Duration(seconds: 10));
            if (memAck.type == 'memoryPage') {
              await applyMemory!(channel.peerId, memAck.header);
              await channel.sendJson('memoryDone');
            }
            return;
          case 'recentList':
            if (peer == null || allowRecent == null || sendRecent == null ||
                !await allowRecent!(peer.device)) {
              await channel.sendJson('error', {'message': '手机未允许查看最新文件，请在手机打开原传并确认'});
              return;
            }
            await _serveRecent(channel, peer);
            return;
          case 'offer':
            await _receiveFile(channel, message.header);
            break;
          case 'ping':
            await channel.sendJson('pong');
            break;
          case 'remoteOtp':
            final otpHandler = onRemoteOtp;
            if (otpHandler == null ||
                fromRelay ||
                !isPrivateLan(socket.remoteAddress) ||
                deviceStore.byId(channel.peerId) == null) {
              await channel.sendJson(
                  'remoteOtpResult', {'error': '仅允许已配对设备在局域网直连'});
              break;
            }
            final otp = await otpHandler(channel.peerId, channel.peerName);
            await channel.sendJson('remoteOtpResult', {
              'otp': otp.otp,
              'passphrase': otp.passphrase,
              'error': otp.error,
              if (otp.fps != null) 'fps': otp.fps,
              if (otp.width != null) 'width': otp.width,
              if (otp.height != null) 'height': otp.height,
            });
            break;
          case 'copyComposite':
            final handler = applyCompositeClipboard;
            if (peer == null || handler == null) {
              await channel.sendJson('copyCompositeResult', {
                'ok': false,
                'message': '对端暂不支持写入剪贴板（请更新电脑端原传）',
              });
              return;
            }
            try {
              final raw = message.header['segments'];
              final segments = <Map<String, dynamic>>[
                if (raw is List)
                  for (final item in raw)
                    if (item is Map) Map<String, dynamic>.from(item),
              ];
              final detail = await handler(channel.peerId, segments);
              await channel
                  .sendJson('copyCompositeResult', {'ok': true, 'detail': detail});
            } catch (error) {
              await channel.sendJson(
                  'copyCompositeResult', {'ok': false, 'message': '$error'});
            }
            return;
          case 'avatar':
            // 头像走独立加密帧（上限 3MB），不再受握手帧大小限制。
            onPeerAvatar?.call(channel.peerId,
                message.payload.isEmpty ? '' : base64Encode(message.payload));
            await channel.sendJson('avatarAck');
            break;
          default:
            await channel.sendJson('error', {'message': '不支持的操作'});
            break;
        }
      }
    } on SocketException {
      // 配对完成或文件结束后，客户端主动关闭连接属于正常流程。
    } catch (error) {
      debugPrint('连接处理失败：$error');
    } finally {
      await _closeChannel(channel);
    }
  }

  Future<void> _serveRecent(SecureChannel channel, DiscoveredDevice peer) async {
    try {
      final selection = RecentSelection(await loadRecentFiles(gateway, records));
      final entries = selection.entries;
      for (var start = 0; start < entries.length; start += 200) {
        await channel.sendJson('recentPage', {
          'items': entries.skip(start).take(200).toList(),
        });
      }
      await channel.sendJson('recentEnd', {'access': await gateway.hasStorageAccess()});
      final choice = await channel.read(timeout: const Duration(minutes: 3));
      if (choice.type != 'recentGet') return;
      final files = await selection.resolve((choice.header['ids'] as List).cast<String>());
      if (deviceStore.byId(peer.device.id)?.publicKey != peer.device.publicKey) return;
      await sendRecent!(peer, files);
      await channel.sendJson('recentQueued');
    } on FileSystemException {
      await channel.sendJson('error', {'message': '手机文件无法读取，请检查权限'});
    } on StateError catch (e) {
      await channel.sendJson('error', {'message': e.message});
    }
  }

  String _favoriteDigest(Map<String, dynamic> data) {
    // 收发时间由本机记录。只比较版本、备注和目录，另行检查正文可用性。
    final stable = {
      for (final name in ['notes', 'folders'])
        name: {
          for (final key in ((data[name] as Map).keys.cast<String>().toList()..sort()))
            key: data[name][key],
        },
    };
    return sha256.convert(utf8.encode(jsonEncode(stable))).toString();
  }

  Future<bool> syncFavorites(String id) async {
    final trusted=deviceStore.byId(id);
    if(trusted==null || readFavorites==null || applyFavorites==null ||
       !_syncing.add(id)) {
      return false;
    }
    SecureChannel? channel;
    try{
      channel=await _openSenderChannel(id,directOnly:true);
      if(channel==null || channel.peerId!=id ||
         trusted.publicKey!=base64Encode(channel.peerPublicKey) ||
         !isPrivateLan(channel.socket.remoteAddress)) {
        return false;
      }
      final local = readFavorites!(id);
      final missing = await _missing(id, local);
      await channel.sendJson('favoritesV1', {
        'listenPort': serverPort, 'digest': _favoriteDigest(local),
        'bodies': _supportsBodies, 'missing': missing.isNotEmpty,
      });
      final reply = await channel.read(timeout: readTimeout);
      if (reply.type == 'favoritesEqual') return missing.isEmpty;
      if (reply.type != 'favoritesPage') return false;
      await channel.sendJson('favoritesPage', local);
      applyFavorites!(id, reply.header);
      final bool complete;
      if (_supportsBodies && reply.header['bodies'] == true) {
        complete = await _pullBodies(channel);
        await _serveBodies(channel);
      } else {
        complete = (await _missing(id, readFavorites!(id))).isEmpty;
      }
      final done = await channel.read(timeout: readTimeout);
      return complete && done.type == 'favoritesDone' && done.header['complete'] != false;
    }catch(_){
      // Old clients and interrupted transfers are retried on the next LAN poll.
      return false;
    }finally{
      if(channel!=null)await _closeChannel(channel);
      _syncing.remove(id);
    }
  }

  /// Only the selected, authenticated Windows peer on the LAN can receive a task.
  Future<SecureChannel?> openAnyChannel(String id) async {
    final trusted = deviceStore.byId(id);
    if (trusted == null || trusted.platform.toLowerCase() != 'windows') {
      return null;
    }
    final channel = await _openSenderChannel(id, directOnly: true);
    if (channel == null) return null;
    if (channel.peerId == id &&
        trusted.publicKey == base64Encode(channel.peerPublicKey) &&
        isPrivateLan(channel.socket.remoteAddress)) {
      return channel;
    }
    await _closeChannel(channel);
    return null;
  }

  /// 局域网直连双向鉴权 RPC：由电脑 Any 安全调用手机端已授权能力。
  Future<Map<String, dynamic>> callPhoneRpc(
    String id,
    String method,
    Map<String, dynamic> params,
  ) async {
    final trusted = deviceStore.byId(id);
    if (trusted == null) {
      return {
        'ok': false,
        'code': 'DEVICE_NOT_FOUND',
        'message': '未找到已配对设备',
      };
    }
    SecureChannel? channel;
    try {
      channel = await _openSenderChannel(id, directOnly: true);
      if (channel == null ||
          channel.peerId != id ||
          trusted.publicKey != base64Encode(channel.peerPublicKey) ||
          !isPrivateLan(channel.socket.remoteAddress)) {
        return {
          'ok': false,
          'code': 'PEER_OFFLINE_OR_UNTRUSTED',
          'message': '对端离线或未通过局域网双向鉴权',
        };
      }
      await channel.sendJson('phoneRpcV1', {
        'listenPort': serverPort,
        'method': method,
        'params': params,
      });
      final reply = await channel.read(timeout: const Duration(seconds: 15));
      if (reply.type != 'phoneRpcReply') {
        return {
          'ok': false,
          'code': 'BAD_REPLY',
          'message': '收到异常 RPC 响应',
        };
      }
      return reply.header;
    } catch (e) {
      return {
        'ok': false,
        'code': 'RPC_FAILED',
        'message': '$e',
      };
    } finally {
      if (channel != null) await _closeChannel(channel);
    }
  }

  /// 课表同步（发起端）：把本机课表推给对端，并接收对端更晚的一份。
  ///
  /// 与收藏同步同构：先给 revision + digest，对端若已有同一份就直接回
  /// `scheduleEqual`，否则互换整份课表。只走已配对的局域网直连。
  Future<bool> syncSchedule(String id) async {
    final trusted = deviceStore.byId(id);
    if (trusted == null ||
        readSchedule == null ||
        applySchedule == null ||
        !_syncingSchedule.add(id)) {
      return false;
    }
    SecureChannel? channel;
    try {
      channel = await _openSenderChannel(id, directOnly: true);
      if (channel == null ||
          channel.peerId != id ||
          trusted.publicKey != base64Encode(channel.peerPublicKey) ||
          !isPrivateLan(channel.socket.remoteAddress)) {
        return false;
      }
      final local = readSchedule!(id);
      await channel.sendJson('scheduleV1', {
        'listenPort': serverPort,
        'revision': local['revision'],
        'digest': local['digest'],
        'cleared': local['cleared'] == true,
        'courses': local['courses'],
        for(final key in ['semester','practices','exams','grades','inferredStartMonday']) if(local.containsKey(key))key:local[key],
      });
      final reply = await channel.read(timeout: const Duration(seconds: 10));
      if (reply.type == 'scheduleEqual') return true;
      if (reply.type == 'scheduleUnsupported') return false;
      if (reply.type != 'schedulePage') return false;
      await applySchedule!(id, reply.header);
      // 合并后本机可能变成更新的一份：回给对端，让它也收敛到同一状态。
      final merged = readSchedule!(id);
      await channel.sendJson('schedulePage', merged);
      return (await channel.read(timeout: const Duration(seconds: 10))).type ==
          'scheduleDone';
    } catch (_) {
      // 对端旧版本、握手被拒、网络中断：下次局域网轮询再试。
      return false;
    } finally {
      if (channel != null) await _closeChannel(channel);
      _syncingSchedule.remove(id);
    }
  }

  // Paired LAN only. Use binary chunks so an image attachment cannot overflow
  // the encrypted frame limit. Only merge a complete validated document.
  static Future<void> _sendHistory(SecureChannel channel,AnySessionStore history)async{
    await _sendDocument(channel,history.historyPayload());
  }
  static Future<void> _sendDocument(SecureChannel channel,Map<String,dynamic> doc)async{
    final bytes=utf8.encode(jsonEncode(doc));
    const chunk=256*1024;
    for(int offset=0;offset<bytes.length;offset+=chunk){
      final end=min(offset+chunk,bytes.length);
      await channel.sendMessage('historyChunk',{'last':end==bytes.length},bytes.sublist(offset,end));
    }
  }
  static Future<void> _receiveHistory(SecureChannel channel,AnySessionStore history)async{
    await history.mergeHistory(await _readDocument(channel));
  }
  static Future<Map<String,dynamic>> _readDocument(SecureChannel channel)async{
    final bytes=BytesBuilder(copy:false);
    while(true){
      final part=await channel.read(timeout:const Duration(seconds:30));
      if(part.type!='historyChunk'||part.payload.isEmpty||bytes.length+part.payload.length>128*1024*1024)throw const FormatException('助手历史分块异常');
      bytes.add(part.payload);
      if(part.header['last']==true)break;
    }
    final payload=jsonDecode(utf8.decode(bytes.takeBytes())) as Map<String,dynamic>;
    return payload;
  }

  SecureChannel? _workSocket;
  int _workGeneration=0;
  final remoteTurns = <(String, String), AnyStreamLedger>{};
  final _localTurns = <String, AnyStreamLedger>{};
  final _live = StreamController<Map<String, dynamic>>.broadcast(sync: true);
  final _cursors = <String, Map<String, int>>{};
  SecureChannel? _mirror;
  int _mirrorGeneration = 0;
  String? _watching;

  void publishWork(AnyStreamLedger log) {
    _localTurns[log.turnId] = log;
    if (_localTurns.length > 12) _localTurns.remove(_localTurns.keys.first);
    _live.add(_startFrame(log));
    log.updates.listen((event) => _live.add(event.toJson()));
  }

  Map<String, dynamic> _startFrame(AnyStreamLedger log) => {
    'sessionId': log.sessionId,
    'turnId': log.turnId,
    'userText': log.userText,
    'timestampMs': log.startedMs,
    ...log.envelope.toJson(),
  };

  Future<void> _serveStreams(
    SecureChannel channel,
    Map<String, dynamic> request,
  ) async {
    final cursors = request['lastSeq'] as Map;
    final active = request['sessionId'];
    if (active is! String || !active.startsWith('work-')) return;
    Future<void> queue = Future.value();
    void send(Map<String, dynamic> frame) {
      queue = queue
          .then((_) async {
            if (deviceStore.byId(channel.peerId)?.publicKey !=
                base64Encode(channel.peerPublicKey)) {
              channel.socket.destroy();
              return;
            }
            await channel.sendJson('anyStreamEvent', frame);
          })
          .catchError((_) {
            channel.socket.destroy();
          });
    }

    for (final log in _localTurns.values) {
      if (log.finished &&
          log.sessionId != active &&
          !cursors.containsKey(log.turnId)) {
        continue;
      }
      final last = cursors[log.turnId] as int? ?? 0;
      final replay = log.replayAfter(last);
      if (log.finished && replay.isEmpty) continue;
      send(_startFrame(log));
      for (final e in replay) {
        send(e.toJson());
      }
    }
    final subscription = _live.stream.listen(send);
    try {
      await channel.read(timeout: const Duration(minutes: 10));
    } finally {
      await subscription.cancel();
    }
  }

  void stopMirror() {
    _mirrorGeneration++;
    _watching = null;
    _mirror?.socket.destroy();
    _mirror = null;
  }

  Future<void> watchWork(
    String peer,
    String active,
    void Function(Map<String, dynamic>) receive,
  ) async {
    if (_watching == peer) return;
    stopMirror();
    final generation = _mirrorGeneration;
    _watching = peer;
    SecureChannel? channel;
    try {
      channel = await openAnyChannel(peer);
      if (channel == null || generation != _mirrorGeneration) return;
      _mirror = channel;
      final cursors = _cursors.putIfAbsent(peer, () => {});
      await channel.sendJson('anyStreamReplay', {
        'sessionId': active,
        'lastSeq': cursors,
      });
      while (generation == _mirrorGeneration) {
        final message = await channel.read(timeout: const Duration(minutes: 2));
        if (generation != _mirrorGeneration ||
            message.type != 'anyStreamEvent' ||
            deviceStore.byId(peer)?.publicKey !=
                base64Encode(channel.peerPublicKey)) {
          return;
        }
        final frame = message.header;
        final String turn = frame['turnId'];
        final int? seq = frame['event_seq'];
        if (seq != null && seq <= (cursors[turn] ?? 0)) continue;
        receive(frame);
        cursors[turn] = seq ?? cursors[turn] ?? 0;
        if (cursors.length > 32) cursors.remove(cursors.keys.first);
      }
    } catch (_) {
      // The next foreground work tick resumes from the last applied event.
    } finally {
      if (generation == _mirrorGeneration) stopMirror();
      if (channel != null) await _closeChannel(channel);
    }
  }

  void stopWorkSync(){
    _workGeneration++;
    _workSocket?.socket.destroy();
    _workSocket=null;
  }
  Future<bool?> syncWork(String id,String active,{bool uploadOnly=false})async{
    final history=assistantHistory;
    final trusted=deviceStore.byId(id);
    if(history==null||trusted==null||!active.startsWith('work-'))return null;
    final generation=++_workGeneration;
    SecureChannel? channel;
    try{
      channel=await _openSenderChannel(id,directOnly:true);
      if(generation!=_workGeneration||channel==null||channel.peerId!=id||trusted.publicKey!=base64Encode(channel.peerPublicKey)||!isPrivateLan(channel.socket.remoteAddress))return null;
      _workSocket=channel;
      final sent=history.pendingWork[active];
      await channel.sendJson('workIndexV1',{'active':active,'uploadOnly':uploadOnly});
      final ack=await _readDocument(channel);
      if(generation!=_workGeneration)return null;
      final known=(ack['known'] as List).cast<String>().toSet();
      await _sendDocument(channel,{...history.workPayload(active,known:known),'known':history.sessionById(active)?.messages.map((m)=>m.id).toList()??[]});
      final reply=await _readDocument(channel);
      if(generation!=_workGeneration)return null;
      final changed=await history.mergeWork(reply,active);
      await history.acknowledgeWork(active,sent);
      return changed||reply['changed']==true;
    }catch(_){return null;}
    finally{
      if(_workSocket==channel)_workSocket=null;
      if(channel!=null)await _closeChannel(channel);
    }
  }
  Future<bool> syncAssistantHistory(String id)async{
    final history=assistantHistory;
    final trusted=deviceStore.byId(id);
    if(history==null||trusted==null||!history.hasHistory)return false;
    final key=trusted.publicKey;
    final digest=history.historyDigest;
    if(_historySent[key]==digest)return true;
    if(!_historyBusy.add(id))return false;
    SecureChannel? channel;
    try{
      channel=await _openSenderChannel(id,directOnly:true);
      if(channel==null||channel.peerId!=id||key!=base64Encode(channel.peerPublicKey)||!isPrivateLan(channel.socket.remoteAddress))return false;
      await channel.sendJson('assistantHistoryV1',{'digest':digest});
      final reply=await channel.read(timeout:const Duration(seconds:10));
      if(reply.type=='historyReady'){
        await _sendHistory(channel,history);
        await _receiveHistory(channel,history);
      }else if(reply.type!='historyEqual'){return false;}
      _historySent[key]=digest;
      return true;
    }catch(_){return false;}
    finally{
      _historyBusy.remove(id);
      if(channel!=null)await _closeChannel(channel);
    }
  }

  /// Any 长期记忆无云端局域网同步（按修订号 + 墓碑双向合并）。
  Future<bool> syncMemory(String id) async {
    final trusted = deviceStore.byId(id);
    if (trusted == null ||
        readMemory == null ||
        applyMemory == null ||
        !_syncingMemory.add(id)) {
      return false;
    }
    SecureChannel? channel;
    try {
      channel = await _openSenderChannel(id, directOnly: true);
      if (channel == null ||
          channel.peerId != id ||
          trusted.publicKey != base64Encode(channel.peerPublicKey) ||
          !isPrivateLan(channel.socket.remoteAddress)) {
        return false;
      }
      final local = readMemory!(id);
      await channel.sendJson('memoryV1', {
        'listenPort': serverPort,
        'digest': local['digest'],
        'entries': local['entries'],
      });
      final reply = await channel.read(timeout: const Duration(seconds: 10));
      if (reply.type == 'memoryEqual') return true;
      if (reply.type != 'memoryPage') return false;
      await applyMemory!(id, reply.header);
      await channel.sendJson('memoryPage', readMemory!(id));
      return (await channel.read(timeout: const Duration(seconds: 10))).type ==
          'memoryDone';
    } catch (_) {
      return false;
    } finally {
      if (channel != null) await _closeChannel(channel);
      _syncingMemory.remove(id);
    }
  }

  Future<int> browseRecent(String deviceId,
      Future<List<String>> Function(List<RecentEntry>, bool) choose) async {
    final channel = await _openSenderChannel(deviceId, directOnly: true);
    if (channel == null) throw StateError('无法直连手机，请确认原传已打开并连接同一热点或局域网');
    try {
      if (!isPrivateLan(channel.socket.remoteAddress)) throw StateError('仅支持局域网直连');
      await channel.sendJson('recentList', {'listenPort': serverPort});
      final files = <RecentEntry>[];
      while (true) {
        final reply = await channel.read(timeout: const Duration(seconds: 75));
        if (reply.type == 'recentEnd') {
          final ids = await choose(files, reply.header['access'] == true);
          if (ids.isEmpty) return 0;
          await channel.sendJson('recentGet', {'ids': ids});
          final answer = await channel.read(timeout: const Duration(seconds: 30));
          if (answer.type != 'recentQueued') throw StateError(answer.header['message'] ?? '手机未能发送，请刷新');
          return ids.length;
        }
        if (reply.type != 'recentPage') {
          final message = reply.header['message'];
          throw StateError(message == '不支持的操作' ? '请先更新手机端原传' : message ?? '手机拒绝了请求');
        }
        for (final item in reply.header['items'] as List) {
          files.add((id: item['id'] as String, name: item['name'] as String,
            size: item['size'] as int, time: DateTime.fromMillisecondsSinceEpoch(item['time'] as int)));
        }
      }
    } finally {
      await _closeChannel(channel);
    }
  }

  final _probing = <String>{};
  Future<void> probeLan(DiscoveredDevice endpoint) async {
    final id = endpoint.device.id;
    if (!_probing.add(id)) return;
    SecureChannel? channel;
    try {
      channel = await _openSenderChannel(id, directOnly: true);
      if (channel == null || !isPrivateLan(channel.socket.remoteAddress)) return;
      await channel.sendJson('ping', {'listenPort': serverPort});
      final response = await channel.read(timeout: const Duration(seconds: 3));
      if (response.type == 'pong' && endpointFor(id)?.host == endpoint.host) {
        onLanContact?.call(endpoint.copyWith(lastSeen: DateTime.now()));
      }
    } catch (_) {
      // Discovery continues while the device is away.
    } finally {
      _probing.remove(id);
      await _closeChannel(channel);
    }
  }

  Future<void> _receiveFile(
      SecureChannel channel, Map<String, dynamic> offer) async {
    final id = offer['id'] as String? ?? '';
    if (!RegExp(r'^[A-Za-z0-9_-]{8,64}$').hasMatch(id)) {
      await channel.sendJson('error', {'message': '传输编号无效'});
      return;
    }
    if (_activeReceiving.contains(id)) {
      // 发送端断线重连时，旧连接可能仍是半开状态、占着这个文件：同一对端的
      // 新 offer 直接接管——关闭旧连接，等它保留断点并释放后再从断点续传。
      final previous = _controls[id]?.channel;
      if (previous != null && previous.peerId == channel.peerId) {
        try {
          previous.socket.destroy();
        } catch (_) {}
        unawaited(_closeChannel(previous));
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (_activeReceiving.contains(id) &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
      if (_activeReceiving.contains(id)) {
        await channel.sendJson('error', {'message': '相同文件正在接收，请稍候'});
        return;
      }
    }
    _activeReceiving.add(id);
    final control = _TransferControl()..channel = channel;
    _controls[id] = control;
    RandomAccessFile? output;
    String? destinationKey;
    File? part;
    File? metadata;
    var status = TransferStatus.waiting;
    var receivedOffset = 0;
    try {
      final isText = offer['kind'] == 'text';
      final name = offer['name'] as String;
      final relativePath = isText
          ? '__text__/$id.txt'
          : safeRelativePath(offer['relativePath'] as String);
      if (_activeDestinations.contains(relativePath)) {
        await channel.sendJson('error', {'message': '相同保存路径正在接收，请稍候'});
        return;
      }
      _activeDestinations.add(relativePath);
      destinationKey = relativePath;
      final size = (offer['size'] as num).toInt();
      final expectedHash = offer['sha256'] as String;
      if (size < 0) throw const FormatException('文件大小无效');
      if (authorizeOffer != null) {
        final granted = await _consentGate(
          channel.peerId,
          name,
          size,
          isText,
          channel.peerName,
        );
        if (!granted) {
          status = TransferStatus.cancelled;
          _upsert(TransferRecord(
            id: id,
            deviceId: channel.peerId,
            deviceName: channel.peerName,
            name: name,
            relativePath: relativePath,
            size: size,
            direction: TransferDirection.receiving,
            status: TransferStatus.cancelled,
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
            sha256: expectedHash,
            isText: isText,
            error: '已拒绝接收',
          ));
          await channel.sendJson('refused', {'message': '对方未接收（已在接收端拒绝）'});
          return;
        }
      }
      final root = await gateway.receiveDirectory();
      final incoming = Directory(p.join(root.path, '.incoming'));
      await incoming.create(recursive: true);
      part = File(p.join(incoming.path, '$id.part'));
      metadata = File(p.join(incoming.path, '$id.json'));
      var offset = 0;
      if (await part.exists() && await metadata.exists()) {
        try {
          final saved =
              jsonDecode(await metadata.readAsString()) as Map<String, dynamic>;
          if (saved['size'] == size && saved['sha256'] == expectedHash) {
            offset = await part.length();
            if (offset > size) offset = 0;
          }
        } catch (_) {
          offset = 0;
        }
      }
      receivedOffset = offset;
      if (offset == 0) {
        await metadata.writeAsString(jsonEncode({
          'name': name,
          'relativePath': relativePath,
          'size': size,
          'sha256': expectedHash,
        }));
      }
      final now = DateTime.now();
      final existingIndex = _records.indexWhere((record) => record.id == id);
      final record = TransferRecord(
        id: id,
        deviceId: channel.peerId,
        deviceName: channel.peerName,
        name: name,
        relativePath: relativePath,
        size: size,
        direction: TransferDirection.receiving,
        status: TransferStatus.transferring,
        createdAt: existingIndex >= 0 ? _records[existingIndex].createdAt : now,
        updatedAt: now,
        bytesTransferred: offset,
        sha256: expectedHash,
        isText: isText,
      );
      _upsert(record);
      // 协商流水线深度：新发送端会带 pipeline 字段，回传表示本端支持；
      // 旧发送端不带该字段时回 1，行为与逐块确认完全一致。
      final requestedWindow = (offer['pipeline'] as num?)?.toInt() ?? 1;
      final negotiatedWindow = requestedWindow < 1
          ? 1
          : (requestedWindow > sendWindowDepth
              ? sendWindowDepth
              : requestedWindow);
      await channel.sendJson('accept', {
        'offset': offset,
        'pipeline': negotiatedWindow,
      });
      // 预读深度不得超过协商窗口：逐块确认的旧发送端发一块就等 ack，
      // 若这里仍预读 3 帧，两端会互等直到超时。
      final prefetchDepth =
          negotiatedWindow < decryptDepth ? negotiatedWindow : decryptDepth;
      // 边写边算 SHA-256，避免收完后再整文件读盘一遍。
      // 续传时先读已有分块再打开写句柄，避免同文件双开冲突。
      final hashSink = AccumulatorSink<Digest>();
      final hashInput = sha256.startChunkedConversion(hashSink);
      final partFile = part;
      if (offset > 0 && await partFile.exists()) {
        await for (final prior in partFile.openRead(0, offset)) {
          hashInput.add(prior);
        }
      }
      output = await partFile.open(mode: FileMode.append);
      if (offset == 0) await output.truncate(0);
      await output.setPosition(offset);
      status = TransferStatus.transferring;
      var writtenSinceFlush = 0;
      // 解密流水线：预读最多 decryptDepth 帧并行解密，按序写盘+回执。
      final inflight = <Future<SecureMessage>>[];
      // 预读到控制帧（pause/cancel/end）后停止预读：其后发送端不会再发数据。
      var controlQueued = false;

      while (true) {
        if (control.pauseRequested) {
          await output.flush();
          status = TransferStatus.paused;
          _upsert(_records.firstWhere((entry) => entry.id == id).revised(
                status: TransferStatus.paused,
                bytesTransferred: offset,
              ));
          await channel.sendJson('pause');
          return;
        }
        if (control.cancelRequested) {
          status = TransferStatus.cancelled;
          _upsert(_records.firstWhere((entry) => entry.id == id).revised(
                status: TransferStatus.cancelled,
                bytesTransferred: offset,
              ));
          await channel.sendJson('cancel');
          return;
        }
        // 预读填满解密流水线：只在确定还有分块未到时预读，
        // 避免把 end 之后的 EOF 读穿（end 之后不会再有帧）。
        while (!controlQueued &&
            inflight.length < prefetchDepth &&
            offset + inflight.length * transferChunkSize < size) {
          final raw = await channel.readRawFrame(timeout: readTimeout);
          inflight.add(channel.decryptRaw(raw));
          // 非末块的分块帧必然大于 1 MiB；不大于它的只能是末块或控制帧，
          // 两种情况都不该再预读，否则会一直阻塞到超时。
          if (raw.length <= transferChunkSize) controlQueued = true;
        }
        final Future<SecureMessage> pending;
        if (inflight.isNotEmpty) {
          pending = inflight.removeAt(0);
        } else {
          // 只剩 end/控制帧：单帧直读。
          final raw = await channel.readRawFrame(timeout: readTimeout);
          pending = channel.decryptRaw(raw);
        }
        final message = await pending;
        if (message.type == 'chunk') {
          if (message.header['id'] != id) {
            throw const SocketException('文件编号不匹配');
          }
          final chunkOffset = (message.header['offset'] as num).toInt();
          if (chunkOffset != offset || message.payload.isEmpty) {
            throw const SocketException('文件分块顺序错误');
          }
          if (offset + message.payload.length > size) {
            throw const SocketException('文件分块超出声明大小');
          }
          await output.writeFrom(message.payload);
          hashInput.add(message.payload);
          offset += message.payload.length;
          receivedOffset = offset;
          writtenSinceFlush += message.payload.length;
          if (writtenSinceFlush >= 8 * 1024 * 1024) {
            await output.flush();
            writtenSinceFlush = 0;
          }
          // 流水线高吞吐下按约 100ms 节流刷新进度，避免 UI 逐块重建。
          final notified = _upsertProgress(
            _records.firstWhere((entry) => entry.id == id).revised(
                  bytesTransferred: offset,
                  status: TransferStatus.transferring,
                ),
          );
          if (notified) onBackgroundMessage?.call('正在接收 $name');
          await channel.sendJson('chunkAck', {'offset': offset});
          continue;
        }
        if (message.type == 'pause') {
          await output.flush();
          status = TransferStatus.paused;
          _upsert(_records.firstWhere((entry) => entry.id == id).revised(
                status: TransferStatus.paused,
                bytesTransferred: offset,
              ));
          await channel.sendJson('paused');
          return;
        }
        if (message.type == 'cancel') {
          status = TransferStatus.cancelled;
          _upsert(_records.firstWhere((entry) => entry.id == id).revised(
                status: TransferStatus.cancelled,
                bytesTransferred: offset,
              ));
          await channel.sendJson('cancel');
          return;
        }
        if (message.type != 'end') throw const SocketException('传输指令无效');
        // 必须收满声明大小才允许进入校验，防止少发时也通过哈希造成缩水。
        if (offset != size) {
          throw SocketException('接收不完整：已收 $offset 字节，应为 $size 字节');
        }
        break;
      }

      await output.flush();
      await output.close();
      output = null;
      _upsert(_records.firstWhere((entry) => entry.id == id).revised(
            status: TransferStatus.verifying,
            bytesTransferred: offset,
          ));
      hashInput.close();
      final actualHash = hashSink.events.isEmpty
          ? sha256.convert(const <int>[]).toString()
          : hashSink.events.single.toString();
      if (actualHash != expectedHash) {
        final failed = await part.open(mode: FileMode.write);
        await failed.truncate(0);
        await failed.close();
        status = TransferStatus.failed;
        _upsert(_records.firstWhere((entry) => entry.id == id).revised(
              status: TransferStatus.failed,
              bytesTransferred: 0,
              error: 'SHA-256 校验不一致，文件未被标记为完成',
            ));
        await channel.sendJson('verifyFailed');
        return;
      }
      // 文字消息不落最终文件：校验通过后还原为正文，临时分块立即清理。
      if (isText) {
        final content = await part.readAsString();
        if (await metadata.exists()) await metadata.delete();
        await part.delete();
        status = TransferStatus.completed;
        _upsert(_records.firstWhere((entry) => entry.id == id).revised(
              status: TransferStatus.completed,
              bytesTransferred: size,
              isText: true,
              textContent: content,
              clearError: true,
            ));
        await channel.sendJson('verified', {'kind': 'text'});
        onBackgroundMessage?.call('等待传输');
        return;
      }
      final destination = await uniqueDestination(root, relativePath);
      await part.rename(destination.path);
      if (await metadata.exists()) await metadata.delete();
      status = TransferStatus.completed;
      _upsert(_records.firstWhere((entry) => entry.id == id).revised(
            status: TransferStatus.completed,
            bytesTransferred: size,
            savePath: destination.path,
            clearError: true,
          ));
      await channel.sendJson('verified', {'savePath': destination.path});
      onBackgroundMessage?.call('等待传输');
    } on SocketException catch (error) {
      // 断线（含读超时）不是取消：保留 .part 与元数据，发送端重连后从断点续传。
      // 真正的取消一定会先收到 cancel 帧，走上面的显式分支并清理半截文件。
      if (status == TransferStatus.transferring ||
          status == TransferStatus.waiting) {
        status = TransferStatus.failed;
        final index = _records.indexWhere((entry) => entry.id == id);
        if (index >= 0) {
          _upsert(_records[index].revised(
            status: TransferStatus.failed,
            bytesTransferred: receivedOffset > 0 ? receivedOffset : null,
            error: '连接中断（${error.message}），已保留断点，发送端重连后自动续传',
          ));
        }
      }
      // 超时不会取消底层 moveNext，不能回到外层循环继续读取旧连接。
      // 交给连接处理器关闭通道，重连时再从断点继续。
      rethrow;
    } catch (error) {
      if (status != TransferStatus.paused &&
          status != TransferStatus.cancelled &&
          status != TransferStatus.completed &&
          status != TransferStatus.failed) {
        final index = _records.indexWhere((entry) => entry.id == id);
        if (index >= 0) {
          _upsert(_records[index].revised(
            status: TransferStatus.failed,
            error: '$error',
          ));
        }
        try {
          await channel.sendJson('error', {'message': '$error'});
        } catch (_) {
          // 网络已断开时无法通知对端。
        }
      }
      rethrow;
    } finally {
      await output?.close();
      // 取消的传输不留半截文件：删掉 .part 与元数据，避免残留残缺品。
      // 暂停/失败仍保留 .part，供“继续”断点续传。
      if (status == TransferStatus.cancelled && part != null) {
        try {
          if (await part.exists()) await part.delete();
        } catch (_) {
          // 文件被占用等情况下删除失败，不影响状态回执。
        }
        if (metadata != null) {
          try {
            if (await metadata.exists()) await metadata.delete();
          } catch (_) {}
        }
      }
      if (destinationKey != null) _activeDestinations.remove(destinationKey);
      if (identical(_controls[id], control)) _controls.remove(id);
      _activeReceiving.remove(id);
    }
  }

  /// 接收确认门：同一设备 60 秒内的会话只询问一次（批量只弹一次窗）；
  /// 拒绝同样记 60 秒，避免旧版本发送端自动重试造成弹窗轰炸。
  Future<bool> _consentGate(
    String peerId,
    String name,
    int size,
    bool isText,
    String peerName,
  ) async {
    final gate = authorizeOffer;
    if (gate == null) return true;
    final now = DateTime.now();
    _consentCache.removeWhere((_, at) => now.difference(at).inSeconds >= 60);
    _denyCache.removeWhere((_, at) => now.difference(at).inSeconds >= 60);
    if (_consentCache.containsKey(peerId)) return true;
    if (_denyCache.containsKey(peerId)) return false;
    final granted = await gate(IncomingOffer(
      name: name,
      size: size,
      isText: isText,
      peerName: peerName,
    ));
    if (granted) {
      _consentCache[peerId] = DateTime.now();
    } else {
      _denyCache[peerId] = DateTime.now();
    }
    return granted;
  }

  void _upsert(TransferRecord record, {bool notify = true}) {
    final index = _records.indexWhere((item) => item.id == record.id);
    final updated = record.revised(updatedAt: DateTime.now());
    // 速率采样：活动传输且字节数增长时喂样本；回退说明重开，作废旧样本。
    final previousBytes = index >= 0 ? _records[index].bytesTransferred : 0;
    if (updated.bytesTransferred > previousBytes && updated.active) {
      _throughput
          .putIfAbsent(updated.id, TransferThroughput.new)
          .add(updated.bytesTransferred, updated.updatedAt);
    } else if (updated.bytesTransferred < previousBytes || !updated.active) {
      _throughput.remove(updated.id);
    }
    if (index >= 0) {
      _records[index] = updated;
    } else {
      _records.add(updated);
    }
    if (_records.length > 200) {
      final removable = _records.indexWhere((item) => !item.active);
      if (removable >= 0) _records.removeAt(removable);
    }
    historyStore.scheduleSave(_records);
    if (notify && !_loading) notifyListeners();
  }

  /// 高频进度更新：状态总是最新，但 notifyListeners 按约 100ms 节流。
  bool _upsertProgress(TransferRecord record) {
    final now = DateTime.now();
    final due = now.difference(_lastProgressNotify).inMilliseconds >= 100;
    if (due) _lastProgressNotify = now;
    _upsert(record, notify: due);
    return due;
  }

  Future<void> _loadHistory() async {
    _loading = true;
    try {
      final loaded = await historyStore.load();
      for (final value in loaded) {
        var record = value;
        if (record.active) {
          // 发出去还没送达的：放回发件箱，启动后自动接着送。
          // 收到一半的：等对方重连续传，这里只标暂停。
          final item = record.item;
          final resendable = item != null &&
              (item.data != null || item.path != null || item.uri != null);
          record = record.direction == TransferDirection.sending && resendable
              ? record.revised(
                  status: TransferStatus.waiting,
                  error: '等对方上线后自动送达')
              : record.revised(
                  status: TransferStatus.paused,
                  error: '应用已重新启动，可点击继续传输');
        }
        _records.add(record);
      }
    } catch (_) {
      // 损坏的历史记录不影响配对与传输服务。
    }
    _loading = false;
    // 发件箱：重新排队。
    final outbox = [
      for (final record in _records)
        if (record.direction == TransferDirection.sending &&
            record.status == TransferStatus.waiting &&
            record.item != null)
          record.id,
    ];
    if (outbox.isNotEmpty) {
      Timer(const Duration(seconds: 3), () => unawaited(_sendQueue(outbox)));
    }
  }

  /// 手机端：向电脑要远程桌面的一次性配对口令。
  Future<({String? host, String? otp, String? passphrase, String? error, int? fps, int? width, int? height})> requestRemoteOtp(
      String deviceId) async {
    SecureChannel? channel;
    try {
      channel = await _openSenderChannel(deviceId, directOnly: true);
      if (channel == null || !isPrivateLan(channel.socket.remoteAddress)) {
        return (
          host: null,
          otp: null,
          passphrase: null,
          error: '请让两台设备连接同一局域网或热点',
          fps: null,
          width: null,
          height: null,
        );
      }
      await channel.sendJson('remoteOtp', {'listenPort': serverPort});
      final reply = await channel.read(timeout: const Duration(seconds: 20));
      if (reply.type != 'remoteOtpResult') {
        return (
          host: null,
          otp: null,
          passphrase: null,
          error: '电脑上的原传版本太旧，请先更新电脑端',
          fps: null,
          width: null,
          height: null,
        );
      }
      return (
        host: channel.socket.remoteAddress.address,
        otp: reply.header['otp'] as String?,
        passphrase: reply.header['passphrase'] as String?,
        error: reply.header['error'] as String?,
        fps: (reply.header['fps'] as num?)?.toInt(),
        width: (reply.header['width'] as num?)?.toInt(),
        height: (reply.header['height'] as num?)?.toInt(),
      );
    } catch (error) {
      return (
        host: null,
        otp: null,
        passphrase: null,
        error: '请求失败：$error',
        fps: null,
        width: null,
        height: null,
      );
    } finally {
      await _closeChannel(channel);
    }
  }

  /// 把本机头像单独推给一台设备；[png] 为空表示清除。成功返回 true。
  /// 旧版对端不认识这条消息会回 error，按失败处理，不影响其他功能。
  Future<bool> sendAvatar(String deviceId, Uint8List png) async {
    SecureChannel? channel;
    try {
      channel = await _openSenderChannel(deviceId);
      if (channel == null) return false;
      await channel.sendMessage('avatar', const {}, png);
      final reply = await channel.read(timeout: const Duration(seconds: 8));
      return reply.type == 'avatarAck';
    } catch (error) {
      debugPrint('头像发送失败：$error');
      return false;
    } finally {
      await _closeChannel(channel);
    }
  }

  /// 手机端把图文混排片段（文本 + 图片 data URL / 文件）发给电脑端，
  /// 绕过手机剪贴板，由电脑端直接写入 Windows 剪贴板。
  Future<String> sendCompositeClipboard(
      String deviceId, List<Map<String, dynamic>> segments) async {
    SecureChannel? channel;
    try {
      channel = await _openSenderChannel(deviceId, directOnly: true);
      if (channel == null) {
        throw StateError('无法直连对端，请确认两台设备在同一局域网且原传在线');
      }
      if (!isPrivateLan(channel.socket.remoteAddress)) {
        throw StateError('仅支持局域网直连');
      }
      await channel.sendJson('copyComposite', {'segments': segments});
      final reply = await channel.read(timeout: const Duration(seconds: 20));
      if (reply.type != 'copyCompositeResult') {
        throw StateError(
            reply.header['message'] as String? ?? '对端不支持接收组合剪贴板');
      }
      if (reply.header['ok'] != true) {
        throw StateError(
            reply.header['message'] as String? ?? '电脑端写入剪贴板失败');
      }
      return '已发送到电脑剪贴板，直接 Ctrl+V';
    } finally {
      await _closeChannel(channel);
    }
  }

  Future<void> _closeChannel(SecureChannel? channel) async {
    if (channel == null) return;
    try {
      await channel.close();
    } catch (_) {
      // 对端先关闭时无需重复报错。
    }
  }

  Future<void> close() async {
    stopMirror();
    await historyStore.close();
    await _server?.close();
    _server = null;
    // 迭代副本：关闭通道会触发接收端 finally 并移除 _controls。
    // 退出=断线，不是取消：先关连接再置标志，避免收发循环抢先发出 cancel，
    // 让对端误删断点（对端应保留 .part，下次启动后续传）。
    for (final control in List.of(_controls.values)) {
      await control.channel?.close();
      control.cancelRequested = true;
    }
    _controls.clear();
    await gateway.closeAllHandles();
    // 给在途接收/发送的 finally 留一拍：释放文件句柄后再让上层退进程/删目录。
    await Future<void>.delayed(const Duration(milliseconds: 80));
  }
}

class _TransferControl {
  bool pauseRequested = false;
  bool cancelRequested = false;

  /// 暂停/取消指令已发出并等过回执，避免异常路径重复发送。
  bool stopSignalled = false;
  SecureChannel? channel;
}

extension TransferRecordRevision on TransferRecord {
  TransferRecord revised({
    String? deviceName,
    int? bytesTransferred,
    int? size,
    TransferItem? item,
    String? sha256,
    TransferStatus? status,
    String? error,
    bool clearError = false,
    String? savePath,
    bool? usedAsSource,
    bool? isText,
    String? textContent,
    DateTime? updatedAt,
  }) =>
      TransferRecord(
        id: id,
        deviceId: deviceId,
        deviceName: deviceName ?? this.deviceName,
        name: name,
        relativePath: relativePath,
        size: size ?? this.size,
        bytesTransferred: bytesTransferred ?? this.bytesTransferred,
        sha256: sha256 ?? this.sha256,
        direction: direction,
        status: status ?? this.status,
        error: clearError ? null : error ?? this.error,
        savePath: savePath ?? this.savePath,
        usedAsSource: usedAsSource ?? this.usedAsSource,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        item: item ?? this.item,
        isText: isText ?? this.isText,
        textContent: textContent ?? this.textContent,
      );
}

bool isPrivateLan(InternetAddress address) {
  final bytes = address.rawAddress;
  return bytes.length == 4 && (bytes[0] == 10 ||
    (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
    (bytes[0] == 192 && bytes[1] == 168));
}
