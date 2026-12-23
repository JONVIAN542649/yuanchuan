import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/chat_models.dart';
import '../models/transfer_models.dart';
import '../reminders/store.dart' show ReminderStore,reminderStore;
import 'any_config.dart';
import 'any_harness.dart' show AnyCancellation, AnyCompletionFn, AnyToolContext;
import 'any_mcp.dart';
import 'goose_acp.dart';
import 'any_remote.dart';
import 'any_memory.dart';
import 'phone_rpc.dart';
import 'any_session_store.dart';
import 'auto_sync.dart';
import 'chat_store.dart';
import 'device_store.dart';
import 'discovery_service.dart';
import 'draft_store.dart';
import 'firewall_check.dart';
import 'hotkey.dart';
import 'identity_service.dart';
import 'netdisk/downloader.dart';
import 'platform_gateway.dart';
import 'plugin_registry.dart';
import 'remote_desktop_service.dart';
import 'schedule_store.dart';
import 'screenshot_service.dart';
import 'secure_channel.dart';
import 'sound_service.dart';
import 'transfer_manager.dart';
import 'tray_service.dart';
import 'update_service.dart';
import 'composite_clipboard.dart';
import 'window_presenter.dart';

/// 应用根导航；接收确认弹窗从任意形态（完整窗/小窗）弹出时使用。
enum DisplayMode { full, panel }

/// 计算桌面端实际界面缩放倍率：基础倍率 × 最大化自适应增益。
double effectiveDesktopUiScale({
  required double baseScale,
  required bool autoZoomOnMaximize,
  required bool maximized,
  required DisplayMode mode,
  required Size windowSize,
}) {
  final base = baseScale.clamp(0.85, 1.5).toDouble();
  if (!autoZoomOnMaximize || !maximized || mode != DisplayMode.full) {
    return base;
  }
  final double boost;
  if (windowSize.width >= 1700) {
    boost = 0.20;
  } else if (windowSize.width >= 1350) {
    boost = 0.15;
  } else {
    boost = 0.08;
  }
  return (base * (1.0 + boost)).clamp(0.85, 1.65).toDouble();
}

/// 应用根导航；接收确认弹窗从任意形态（完整窗/小窗/悬浮条）弹出时使用。
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

/// 一条等待用户确认的接收请求。
class ConsentRequest {
  ConsentRequest(this.offer) : id = randomId();

  final String id;
  final IncomingOffer offer;
  final Completer<bool> completer = Completer<bool>();
}

/// 6 位设备码配对时，把对端公钥绑到人工确认上，避免窗口期内陌生人抢先配对。
class PairingConfirmRequest {
  PairingConfirmRequest(this.hello) : id = randomId();

  final String id;
  final HelloMessage hello;
  final Completer<bool> completer = Completer<bool>();

  /// 短指纹，便于用户口头核对。
  String get fingerprint {
    final key = base64Encode(hello.publicKey);
    return key.length <= 12
        ? key
        : '${key.substring(0, 8)}…${key.substring(key.length - 4)}';
  }
}

class PairingOffer {
  const PairingOffer({
    required this.qrPayload,
    required this.deviceCode,
    required this.hosts,
    required this.port,
    this.relay,
  });

  final String qrPayload;
  final String deviceCode;
  final List<String> hosts;
  final int port;

  /// `host:port` 形式的中继地址；null 表示中继不可用，仅限局域网配对。
  final String? relay;

  PairingOffer withHosts(List<String> addresses) {
    if (addresses.isEmpty || listEquals(hosts, addresses)) return this;
    final payload = jsonDecode(qrPayload) as Map<String, dynamic>;
    payload['host'] = addresses.first;
    payload['hosts'] = addresses;
    return PairingOffer(
      qrPayload: jsonEncode(payload),
      deviceCode: deviceCode,
      hosts: addresses,
      port: port,
      relay: relay,
    );
  }

  Stream<PairingOffer> watchAddresses() async* {
    var current = this;
    while (true) {
      await Future<void>.delayed(const Duration(seconds: 3));
      try {
        final updated = current.withHosts(await localIPv4Addresses());
        if (updated != current) {
          current = updated;
          yield current;
        }
      } on SocketException {
        // 正在切换网络，等下次获得地址时更新。
      }
    }
  }
}

class AnyLiveTurn {
  AnyLiveTurn(this.sessionId, this.turnId);
  final String sessionId, turnId;
  int lastSeq = 0;
  bool gap = false;
  final tools = <String>[];
  final thought = StringBuffer(), answer = StringBuffer();
}

class AnyLiveNotifier extends ChangeNotifier {
  AnyLiveTurn? value;
  void show(AnyLiveTurn? turn) {
    value = turn;
    notifyListeners();
  }
}

class AppState extends ChangeNotifier {
  final anyLive = AnyLiveNotifier();
  final _mirrored = <String, AnyLiveTurn>{};
  String? lastAnyComputer;
  void stopAnyMirror() => _transferManager?.stopMirror();
  void publishWork(AnyStreamLedger log) => _transferManager?.publishWork(log);
  String get anyDeviceName =>
      _transferManager?.identity.name ?? defaultDeviceName;

  void mirrorFrame(Map<String, dynamic> frame) {
    final String session = frame['sessionId'], turn = frame['turnId'];
    if (_disposed || !session.startsWith('work-')) return;
    final time = DateTime.fromMillisecondsSinceEpoch(frame['timestampMs']);
    final old = anySessions.sessionById(session);
    if (old?.messages.any((m) => m.id == 'a-$turn') == true) {
      _mirrored.remove(turn);
      if (anyLive.value?.turnId == turn) anyLive.show(null);
      return;
    }
    void merge(String role, String content, [String thought = '']) {
      final message = AnyChatMessage(
        id: role == 'user' ? 'u-$turn' : 'a-$turn',
        role: role,
        content: content,
        thought: thought,
        timestamp: time,
      );
      final entry =
          old ??
          AnySession(
            id: session,
            title: content.isEmpty
                ? '新对话'
                : String.fromCharCodes(content.runes.take(18)),
            createdAt: time,
            updatedAt: time,
          );
      unawaited(
        anySessions.mergeWork({
          'sessions': [
            entry.copyWith(messages: [message], updatedAt: time).toJson(),
          ],
          'deleted': [],
          'rewound': [],
        }, session),
      );
    }

    if (frame.containsKey('userText')) {
      if (_mirrored.containsKey(turn)) return;
      if (_mirrored.length >= 16) _mirrored.remove(_mirrored.keys.first);
      merge('user', frame['userText']);
      anyLive.show(_mirrored[turn] = AnyLiveTurn(session, turn));
      return;
    }
    final live = _mirrored[turn];
    if (live == null) return;
    final e = AnyStreamEvent.fromJson(frame);
    if (e.eventSeq <= live.lastSeq) return;
    if (e.eventSeq != live.lastSeq + 1) live.gap = true;
    live.lastSeq = e.eventSeq;
    switch (e.kind) {
      case 'thinking_delta':
        live.thought.write(e.text);
      case 'text_delta':
        live.answer.write(e.text);
      case 'tool_call':
      case 'tool_result':
        live.tools.add(e.text);
      case 'done':
      case 'error':
        merge(
          'assistant',
          e.kind == 'error'
              ? '${live.answer}\n${e.text}'
              : live.gap || live.answer.isEmpty
              ? e.text
              : live.answer.toString(),
          live.thought.toString(),
        );
        _mirrored.remove(turn);
        if (anyLive.value == live) anyLive.show(null);
        return;
    }
    anyLive.show(live);
  }

  AppState(
      {bool startSilent = false,
      List<PluginDescriptor>? pluginCatalog,
      this.anyCompletion,
      this.aiReminderStore})
      : _startSilent = startSilent,
        pluginRegistry = PluginRegistry(catalog: pluginCatalog);

  String get _scaleKey =>
      Platform.isAndroid ? '$_fontScaleKey.v2' : _fontScaleKey;
  static const _fontScaleKey = 'local_file_drop.display.font_scale';
  static const _uiScaleKey = 'local_file_drop.display.ui_scale';
  static const _autoZoomOnMaximizeKey =
      'local_file_drop.display.auto_zoom_maximize';
  static const _askReceiveKey = 'local_file_drop.receive.ask';
  static const _recentAlwaysAllowKey = 'local_file_drop.recent.always_allow';
  static const _recentAlwaysAllowAllKey =
      'local_file_drop.recent.always_allow_all';

  final IdentityService identityService = IdentityService();
  final PlatformGateway gateway = PlatformGateway();
  final DeviceStore deviceStore = DeviceStore();
  final DraftStore draftStore = DraftStore();
  final goose = GooseAcp();
  bool _remoteBusy = false;
  AnyCancellation? _activeRemoteToken;
  Completer<void>? _remoteDone;
  Future<bool> confirmAny(String title, String details) async {
    final context = navigatorKey.currentState?.overlay?.context;
    if (context == null || _disposed) return false;
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(title),
            content: SingleChildScrollView(child: SelectableText(details)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('拒绝'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('仅允许这次'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _acceptAnyTask(
    SecureChannel channel,
    Map<String, dynamic> data,
  ) async {
    final turns = transferManager.remoteTurns;
    final turn = data['turnId'];
    if (turn is String && turns.containsKey((channel.peerId, turn))) {
      await resumeAnyTask(channel, data, turns[(channel.peerId, turn)]);
      return;
    }
    if (_remoteBusy) {
      if (_activeRemoteToken?.stopped == true) {
        await _remoteDone?.future.timeout(
          const Duration(seconds: 3),
          onTimeout: () {},
        );
      }
      if (_remoteBusy) {
        try {
          await channel.sendJson('anyError', {'text': '电脑正在处理上一条任务，请稍候重试'});
        } catch (_) {}
        return;
      }
    }
    _remoteBusy = true;
    final done = _remoteDone = Completer<void>();
    try {
      await serveAnyTask(
        channel,
        data,
        (prompt, effort, token, delta, tool, ask) async {
          _activeRemoteToken = token;
          final peer = deviceStore.byId(channel.peerId);
          final resolved = anyConfig.resolveModel(workMode: true);
          if (peer == null || resolved == null) throw StateError('未配置电脑工作模型');
          token.check();
          final auto = anyConfig.autoExecute;
          if (deviceStore.byId(channel.peerId)?.publicKey != peer.publicKey) {
            throw StateError('配对已解除');
          }
          return goose.run(
            provider: resolved.$1,
            model: resolved.$2,
            effort: anyReasoningEffortOptions.any((e) => e.$1 == effort)
                ? effort
                : 'auto',
            prompt: prompt,
            context: AnyToolContext(
              reminderStore: aiReminderStore ?? reminderStore,
              memoryStore: anyMemory,
              searchConfig: anyConfig.search,
              scheduleStore: scheduleStore,
              chatStore: maybeChatStore,
              sendToPeer: sendTextByPeerQuery,
              workspaceDir: anyWorkspaceDir,
              mcpManager: mcpClient,
              callPhoneRpc: callPhoneRpcByQuery,
            ),
            token: token,
            ask: (s) async =>
                await ask(s) &&
                !token.stopped &&
                deviceStore.byId(channel.peerId)?.publicKey == peer.publicKey,
            config: anyConfig,
            auto: auto,
            delta: delta,
            tool: tool,
          );
        },
        onStart: (log) {
          turns[(channel.peerId, log.turnId)] = log;
          if (turns.length > 12) turns.remove(turns.keys.first);
          mirrorFrame({
            'sessionId': log.sessionId,
            'turnId': log.turnId,
            'timestampMs': log.startedMs,
            'userText': log.userText,
          });
          log.updates.listen((event) => mirrorFrame(event.toJson()));
        },
      );
    } finally {
      _activeRemoteToken = null;
      _remoteBusy = false;
      if (!done.isCompleted) done.complete();
    }
  }

  final AnyConfigStore anyConfig = AnyConfigStore();
  final AnySessionStore anySessions = AnySessionStore();
  final McpClientManager mcpClient = McpClientManager();
  final PhoneRpcService phoneRpc = PhoneRpcService();

  Future<Map<String, dynamic>> callPhoneRpcByQuery(
    String peerQuery,
    String method,
    Map<String, dynamic> params,
  ) async {
    final q = peerQuery.trim().toLowerCase();
    final candidates = deviceStore.devices
        .where((d) =>
            d.id.toLowerCase() == q ||
            d.name.toLowerCase().contains(q) ||
            (q.isEmpty && d.platform.toLowerCase() == 'android'))
        .toList();
    if (candidates.isEmpty) {
      return {
        'ok': false,
        'code': 'DEVICE_NOT_FOUND',
        'message': '未找到匹配的已配对手机：$peerQuery',
      };
    }
    return transferManager.callPhoneRpc(candidates.first.id, method, params);
  }
  AnyMemoryStore? _anyMemory;
  String? _anyWorkspaceDir;

  /// Any 工作模式的文件工作区（应用文档目录下的 YuanChuanAnyWorkspace）。
  String? get anyWorkspaceDir => _anyWorkspaceDir;

  AnyMemoryStore get anyMemory =>
      _anyMemory ??= AnyMemoryStore(localDeviceId: identityService.identity.id);
  TransferManager? _transferManager;
  ChatStore? _chatStore;
  AutoSyncService? _autoSync;
  TransferManager get transferManager => _transferManager!;
  ChatStore get chatStore => _chatStore!;
  bool get hasAutoSync => _autoSync != null;
  AutoSyncService get autoSync => _autoSync!;

  /// 插件注册表（哪些插件已添加、顺序、是否显示在首页 / 左栏）。
  final PluginRegistry pluginRegistry;
  final AnyCompletionFn? anyCompletion;
  final ReminderStore? aiReminderStore;

  /// 课表插件数据。设备 id 在 [init] 里拿到后再绑定。
  ScheduleStore? _scheduleStore;
  ScheduleStore get scheduleStore => _scheduleStore!;
  ScheduleStore? get maybeScheduleStore => _scheduleStore;
  ChatStore? get maybeChatStore => _chatStore;

  Future<String> sendTextByPeerQuery(String peerQuery, String text) async {
    final q = peerQuery.trim().toLowerCase();
    DiscoveredDevice? target;
    for (final d in devices) {
      if (d.device.id.toLowerCase() == q ||
          d.device.name.toLowerCase().contains(q)) {
        target = d;
        break;
      }
    }
    target ??= onlineDevices.isNotEmpty ? onlineDevices.first : null;
    if (target == null) throw StateError('未找到目标设备：$peerQuery');
    await chatStore.sendText(target, text);
    return '已发给 ${target.device.name}：$text';
  }

  @visibleForTesting
  void attachTestStores({
    required TransferManager transferManager,
    required ChatStore chatStore,
    ScheduleStore? scheduleStore,
  }) {
    _transferManager = transferManager;
    _chatStore = chatStore;
    _scheduleStore = scheduleStore ?? _scheduleStore;
  }

  bool _disposed = false;

  /// 应用内字体缩放。独立于系统字体，避免系统超大字号把布局挤坏。
  static double get defaultFontScale => 1.0;
  static String? get defaultFontFamily => Platform.isAndroid ? 'serif' : null;
  final ValueNotifier<double> fontScaleNotifier =
      ValueNotifier(defaultFontScale);
  double get fontScale => fontScaleNotifier.value;

  static const double defaultUiScale = 1.0;
  final ValueNotifier<double> uiScaleNotifier = ValueNotifier(defaultUiScale);
  double get uiScale => uiScaleNotifier.value;
  final ValueNotifier<bool> autoZoomOnMaximizeNotifier = ValueNotifier(true);
  bool get autoZoomOnMaximize => autoZoomOnMaximizeNotifier.value;

  /// 接收前询问（Quick Share 精华）：开启后每个新会话弹窗确认，默认关闭。
  bool _askBeforeReceive = false;
  bool get askBeforeReceive => _askBeforeReceive;

  /// 「最新」免确认共享：deviceId -> publicKey。
  bool _recentAlwaysAllowAll = false;
  final Map<String, String> _recentAlwaysAllow = {};

  /// 等待用户确认的接收请求（弹窗在覆盖此列表）。
  final List<ConsentRequest> pendingConsents = [];

  /// 等待用户确认的 6 位码配对（绑定对端公钥）。
  final List<PairingConfirmRequest> pendingPairingConfirms = [];

  /// 静默启动：只驻托盘、不显示任何窗口（开机自启用）。
  final bool _startSilent;
  final Map<String, DiscoveredDevice> _discovered = {};
  // 反向配对用：记住广播里见过但尚未配对的设备地址（PairDrop 双向性）。
  final Map<String, DiscoveredDevice> _unpairedSeen = {};
  DiscoveryService? _discovery;
  Timer? _onlineTimer;
  // 配对窗口期内可用的全部令牌：二维码令牌 + 设备码，共用同一有效期。
  final Set<String> _pairingTokens = {};
  DateTime? _pairingExpires;
  DisplayMode _displayMode = DisplayMode.full;
  final Set<String> _copiedReceived = {};
  // 只对本次运行期间收到的内容亮红点，避免历史记录每次启动都提示。
  final DateTime _sessionStartedAt = DateTime.now();
  bool initialized = false;
  String? startupError;

  static const _kAutoCopy = 'local_file_drop.auto_copy_received';
  static const _messageSoundKey = 'local_file_drop.sound.message';
  static const _todoSoundKey = 'local_file_drop.sound.todo';

  /// 收到内容自动复制到剪贴板（个人工具，默认开）。
  bool autoCopyReceived = true;
  String messageSound = defaultNotificationSoundId;
  String todoSound = defaultNotificationSoundId;
  final Set<String> _autoHandled = {};
  final List<String> _pendingCopyFiles = [];
  Timer? _copyTimer;

  /// Alt+A 被其他软件（QQ/微信截图等）占用时为 true。
  bool screenshotHotkeyUnavailable = false;

  /// 截图快捷键（Win32 修饰键 + 虚拟键码），默认 Alt+A。
  int hotkeyMods = modAlt;
  int hotkeyKey = 0x41;

  /// 鼠标侧键截图：0 关闭，1 后退侧键，2 前进侧键。
  int mouseHotkey = 0;
  String get screenshotHotkeyLabel => hotkeyLabel(hotkeyMods, hotkeyKey);

  static const _hotkeyModsKey = 'local_file_drop.hotkey.mods';
  static const _hotkeyKeyKey = 'local_file_drop.hotkey.key';
  static const _mouseHotkeyKey = 'local_file_drop.hotkey.mouse';
  static const _fontFamilyKey = 'local_file_drop.display.font_family';
  static const _avatarKey = 'local_file_drop.self.avatar';

  /// 界面字体；null 为默认。
  final ValueNotifier<String?> fontFamilyNotifier =
      ValueNotifier(defaultFontFamily);

  /// 深浅色：跟随系统 / 浅色 / 深色。
  final ValueNotifier<ThemeMode> themeModeNotifier =
      ValueNotifier(ThemeMode.system);
  static const _themeModeKey = 'local_file_drop.display.theme_mode';

  Future<void> setThemeMode(ThemeMode mode) async {
    themeModeNotifier.value = mode;
    if (isDesktop) {
      WindowPresenter.themeOverride = switch (mode) {
        ThemeMode.dark => ui.Brightness.dark,
        ThemeMode.light => ui.Brightness.light,
        ThemeMode.system => null,
      };
      WindowPresenter.refreshCaption();
    }
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_themeModeKey, mode.name);
  }

  /// 本机头像（PNG base64），配对/连接时发给对方。
  String? selfAvatar;
  String? _selfAvatarDecodedFrom;
  Uint8List? _selfAvatarBytes;

  /// 解码后的本机头像。缓存同一份字节：每次 build 都重新 base64Decode
  /// 会生成新的图片对象，头像就会反复重载、一直闪。
  Uint8List? get selfAvatarBytes {
    final raw = selfAvatar;
    if (raw == null) return null;
    if (raw != _selfAvatarDecodedFrom) {
      _selfAvatarDecodedFrom = raw;
      try {
        _selfAvatarBytes = base64Decode(raw);
      } catch (_) {
        _selfAvatarBytes = null;
      }
    }
    return _selfAvatarBytes;
  }

  Future<void> _loadHotkeys() async {
    final preferences = await SharedPreferences.getInstance();
    hotkeyMods = preferences.getInt(_hotkeyModsKey) ?? modAlt;
    hotkeyKey = preferences.getInt(_hotkeyKeyKey) ?? 0x41;
    mouseHotkey = preferences.getInt(_mouseHotkeyKey) ?? 0;
    await _applyHotkeys();
  }

  Future<void> _applyHotkeys() async {
    if (!Platform.isWindows) return;
    final ok = await TrayService.instance.setHotkey(hotkeyMods, hotkeyKey);
    screenshotHotkeyUnavailable = hotkeyKey != 0 && !ok;
    await TrayService.instance.setMouseHotkey(mouseHotkey);
    notifyListeners();
  }

  /// 修改截图快捷键。返回 false 表示被其他软件占用（已回退为旧快捷键）。
  Future<bool> setScreenshotHotkey(int mods, int key) async {
    final oldMods = hotkeyMods;
    final oldKey = hotkeyKey;
    hotkeyMods = mods;
    hotkeyKey = key;
    final ok = key == 0 || await TrayService.instance.setHotkey(mods, key);
    if (!ok) {
      hotkeyMods = oldMods;
      hotkeyKey = oldKey;
      await TrayService.instance.setHotkey(oldMods, oldKey);
      notifyListeners();
      return false;
    }
    if (key == 0) await TrayService.instance.setHotkey(0, 0);
    screenshotHotkeyUnavailable = false;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setInt(_hotkeyModsKey, mods);
    await preferences.setInt(_hotkeyKeyKey, key);
    notifyListeners();
    return true;
  }

  Future<void> setMouseHotkey(int button) async {
    mouseHotkey = button;
    await TrayService.instance.setMouseHotkey(button);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setInt(_mouseHotkeyKey, button);
    notifyListeners();
  }

  Future<void> setFontFamily(String? family) async {
    fontFamilyNotifier.value = family;
    final preferences = await SharedPreferences.getInstance();
    if (family == null) {
      await preferences.setString(_fontFamilyKey, '');
    } else {
      await preferences.setString(_fontFamilyKey, family);
    }
  }

  /// 设置本机头像（已压缩的 PNG base64）；null 清除。
  Future<void> setSelfAvatar(String? base64Png) async {
    selfAvatar = base64Png;
    SecureChannel.localAvatar = base64Png;
    final preferences = await SharedPreferences.getInstance();
    if (base64Png == null) {
      await preferences.remove(_avatarKey);
    } else {
      await preferences.setString(_avatarKey, base64Png);
    }
    // 头像变了：所有设备都要重新推一次。
    _avatarPushed.clear();
    notifyListeners();
    for (final device in onlineDevices) {
      _pushAvatarTo(device.device.id);
    }
  }

  /// 本次运行里已经成功推过当前头像的设备。
  final Set<String> _avatarPushed = {};
  final Set<String> _avatarPushing = {};

  /// 单独推送本机头像（不受握手帧大小限制）。设备上线、头像变更时调用。
  void _pushAvatarTo(String deviceId) {
    if (_avatarPushed.contains(deviceId) || !_avatarPushing.add(deviceId)) {
      return;
    }
    final raw = selfAvatar;
    final bytes =
        raw == null ? Uint8List(0) : (selfAvatarBytes ?? Uint8List(0));
    unawaited(transferManager.sendAvatar(deviceId, bytes).then((ok) {
      // 推送期间头像又改了，就不算推过，下次上线重推。
      if (ok && raw == selfAvatar) _avatarPushed.add(deviceId);
    }).whenComplete(() => _avatarPushing.remove(deviceId)));
  }

  /// 本机默认名（机型 / 电脑名），昵称留空时使用。
  String get defaultDeviceName => identityService.defaultName;

  Future<void> setRemark(String deviceId, String? remark) async {
    await deviceStore.setRemark(deviceId, remark);
    notifyListeners();
  }

  void _savePeerAvatar(String id, String? avatar) {
    if (avatar == null || avatar.isEmpty) return;
    unawaited(deviceStore.setAvatar(id, avatar));
  }

  bool _capturing = false;

  // ───── “已使用”自动判定 ─────
  // 收到的文件放进剪贴板后，用户在别的应用里 Ctrl+V 就算用过了。
  // Windows 没有“被粘贴”的通知，所以这样判断：文件在剪贴板里时，
  // 原传不在前台、用户按下了 Ctrl+V（由键盘钩子不可得，退而求其次）——
  // 实际采用：文件进剪贴板后，只要用户切到别的应用并且剪贴板内容被替换
  // 或者过了 3 秒仍停留在别的应用，就视为已经拿去用了。
  List<String> _clipboardFiles = const [];
  DateTime? _clipboardArmedAt;

  void _armUseTracking(List<String> files) {
    _clipboardFiles = files;
    _clipboardArmedAt = DateTime.now();
  }

  /// 剪贴板变化：自己刚放进去的不算；内容被别的东西替换时，
  /// 如果期间用户离开过原传（去别的应用粘贴了），就标记为已用。
  void _onClipboardChanged() {
    final armed = _clipboardArmedAt;
    if (armed == null || _clipboardFiles.isEmpty) return;
    if (DateTime.now().difference(armed).inMilliseconds < 800) return;
    if (_leftAppSince(armed)) {
      chatStore.markUsedByPaths(_clipboardFiles);
    }
    _clipboardFiles = const [];
    _clipboardArmedAt = null;
  }

  DateTime? _lastBackground;
  AppLifecycleListener? _lifecycle;

  bool _leftAppSince(DateTime time) {
    final left = _lastBackground;
    return left != null && left.isAfter(time);
  }

  /// 窗口失去焦点时调用：剪贴板里是刚收到的文件，且用户离开原传超过
  /// 3 秒（多半去别的应用粘贴了），就记为已用。
  void onAppBackground() {
    _lastBackground = DateTime.now();
    final files = _clipboardFiles;
    final armed = _clipboardArmedAt;
    if (files.isEmpty || armed == null) return;
    Timer(const Duration(seconds: 3), () {
      if (_clipboardArmedAt == armed &&
          _leftAppSince(armed) &&
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        chatStore.markUsedByPaths(files);
      }
    });
  }

  /// 文件被拖出去 / 手动复制 / 打开过：直接记为已用。
  void markFilesUsed(List<String> paths) => chatStore.markUsedByPaths(paths);

  /// 截图框选中再按一次截图键（键盘快捷键 / 鼠标侧键）：由遮罩层注册，
  /// 用于“同一个键完成截图并复制”。
  VoidCallback? onScreenshotKeyAgain;

  Future<void> setAutoCopyReceived(bool value) async {
    autoCopyReceived = value;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(_kAutoCopy, value);
    notifyListeners();
  }

  Future<void> setMessageSound(String soundId) async {
    messageSound = normalizeSoundId(soundId);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_messageSoundKey, messageSound);
    notifyListeners();
  }

  Future<void> setTodoSound(String soundId) async {
    todoSound = normalizeSoundId(soundId);
    SoundService.todoSoundId = todoSound;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_todoSoundKey, todoSound);
    if (gateway.isAndroid) {
      unawaited(gateway.setTodoSound(todoSound));
    }
    notifyListeners();
  }

  /// 接收完成的处理：Android 图片入相册；按设置把文字/文件放进剪贴板。
  void _onTransfersForAutoCopy() {
    for (final record in transferManager.records) {
      if (record.direction != TransferDirection.receiving ||
          record.status != TransferStatus.completed) {
        continue;
      }
      // 只处理本次运行期间完成的，历史记录不重复复制。
      if (!record.updatedAt.isAfter(_sessionStartedAt)) continue;
      if (!_autoHandled.add(record.id)) continue;
      unawaited(_handleReceived(record));
    }
  }

  Future<void> _handleReceived(TransferRecord record) async {
    try {
      final path = record.savePath;
      final isImage = path != null && chatKindIsImage(path);
      if (gateway.isAndroid && isImage) {
        await gateway.scanMedia(path);
      }
      if (gateway.isAndroid) {
        // 微信式横幅：应用不在前台时弹出（前台时聊天框里已经能看到）。
        final foreground =
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
        if (!foreground) {
          final text = record.textContent ?? '';
          await gateway.showMessageNotification(
            title: record.deviceName,
            body: record.isTextRecord
                ? (text.length > 200 ? '${text.substring(0, 200)}…' : text)
                : (isImage ? '[图片] ${record.name}' : '[文件] ${record.name}'),
            imagePath: isImage ? path : null,
            sound: messageSound,
          );
        }
      } else if (Platform.isWindows && messageSound != 'mute') {
        final focused = await WindowPresenter.isFocused();
        if (!focused) unawaited(SoundService.play(messageSound));
      }
      if (!autoCopyReceived ||
          (gateway.isAndroid && !autoSync.clipboardEnabled)) {
        return;
      }
      if (record.isTextRecord) {
        final text = record.textContent;
        if (text == null || text.isEmpty) return;
        autoSync.markClipboardKnown(text);
        await Clipboard.setData(ClipboardData(text: text));
        return;
      }
      if (Platform.isWindows && path != null) {
        // 一批文件陆续完成：攒 800ms 合成一次剪贴板，Ctrl+V 一次粘贴全部。
        _pendingCopyFiles.add(path);
        _copyTimer?.cancel();
        _copyTimer = Timer(const Duration(milliseconds: 800), () {
          final files = List<String>.of(_pendingCopyFiles);
          _pendingCopyFiles.clear();
          unawaited(WindowPresenter.copyFilesToClipboard(files)
              .then((_) => _armUseTracking(files))
              .catchError((Object _) {}));
        });
      }
    } catch (error) {
      debugPrint('自动复制失败：$error');
    }
  }

  /// 微信式截图：冻结的全屏画面（物理像素）；非空时界面显示框选遮罩。
  ui.Image? screenshotImage;

  /// 截图时记录的窗口边框（物理像素），用于微信式自动吸附。
  List<ui.Rect> screenshotWindows = const [];
  DiscoveredDevice? _shotTarget;

  /// Alt+A / 截图按钮：藏起窗口 → 抓屏 → 全屏遮罩框选。
  Future<void> captureAndSendScreenshot([DiscoveredDevice? target]) async {
    if (!Platform.isWindows) return;
    if (_capturing) {
      // 已经在框选：再按一次截图键 = 复制当前选区并结束。
      onScreenshotKeyAgain?.call();
      return;
    }
    _capturing = true;
    _shotTarget = target;
    try {
      await WindowPresenter.hideForCapture();
      // 窗口不再先隐藏，所以不用等它消失：按下快捷键立刻抓屏。
      screenshotWindows = ScreenshotService.visibleWindowRects();
      // 先盖上“定格幕布”（和屏幕一模一样的截图），之后的切换用户都看不到。
      await WindowPresenter.freezeScreen();
      final image = await ScreenshotService.captureScreen();
      if (image == null) {
        _capturing = false;
        await WindowPresenter.exitOverlay();
        return;
      }
      screenshotImage = image;
      notifyListeners();
      await WindowPresenter.enterOverlay();
    } catch (error) {
      debugPrint('截图失败：$error');
      screenshotImage?.dispose();
      screenshotImage = null;
      _capturing = false;
      notifyListeners();
      await WindowPresenter.exitOverlay();
    }
  }

  /// 框选结束。[region] 为 null 表示取消；[send] 为 false 时只复制。
  Future<void> finishScreenshot(
    ui.Rect? region, {
    bool send = true,
    Uint8List? editedPng,
  }) async {
    final image = screenshotImage;
    // 先盖上定格幕布，再让遮罩透明、切回原来的界面：中间过程全在幕布后面。
    await WindowPresenter.showFreeze();
    WindowPresenter.concealOverlay();
    screenshotImage = null;
    screenshotWindows = const [];
    notifyListeners();
    try {
      await WindowPresenter.exitOverlay()
          .timeout(const Duration(seconds: 2), onTimeout: () {});
    } catch (_) {
      // 窗口恢复失败也不能让截图功能永久卡死。
    }
    _capturing = false;
    if (image == null) return;
    if (region == null || region.width < 3 || region.height < 3) {
      image.dispose();
      return;
    }
    try {
      final path = editedPng != null
          ? await ScreenshotService.savePngBytes(editedPng)
          : await ScreenshotService.saveRegion(image, region);
      // 和微信一样：截图同时放进剪贴板，可直接粘贴到别处。
      await WindowPresenter.copyFilesToClipboard([path])
          .catchError((Object _) {});
      if (!send) return;
      final online = onlineDevices;
      final device = _shotTarget ??
          (online.isNotEmpty
              ? online.first
              : (devices.isNotEmpty ? devices.first : null));
      if (device == null) return;
      final items = await gateway.itemsFromPaths([path]);
      if (items.isEmpty) return;
      await chatStore.sendFiles(device, items);
      TrayService.instance.showBalloon('截图已发送到 ${device.device.name}');
    } catch (error) {
      debugPrint('截图保存失败：$error');
    } finally {
      image.dispose();
    }
  }

  bool? _lastTaskbarLight;

  /// 托盘图标：保持与任务栏深浅主题一致，绝不回退覆盖成固定白线版。
  void _syncTrayIcon() {
    if (!Platform.isWindows || !initialized) return;
    if (_lastTaskbarLight == null) {
      unawaited(_refreshTrayThemeIcon());
    }
  }

  /// Windows 入站防火墙自检结果；null 表示未检测/无需提示。
  FirewallStatus? firewallStatus;
  bool firewallFixing = false;
  bool firewallDismissed = false;

  bool get showFirewallWarning =>
      !firewallDismissed && (firewallStatus?.needsAttention ?? false);

  Future<void> checkFirewall() async {
    if (!Platform.isWindows) return;
    firewallStatus = await FirewallCheck.probe();
    notifyListeners();
  }

  /// 一键修复：弹 UAC 添加放行规则，之后重新检测。
  Future<bool> fixFirewall() async {
    if (firewallFixing) return false;
    firewallFixing = true;
    notifyListeners();
    try {
      await FirewallCheck.fix();
      await checkFirewall();
      return !(firewallStatus?.needsAttention ?? true);
    } finally {
      firewallFixing = false;
      notifyListeners();
    }
  }

  Future<void> restoreFirewallHint() async {
    final prefs = await SharedPreferences.getInstance();
    firewallDismissed = firewallDismissed || (prefs.getBool('firewallHintDismissed') ?? false);
  }

  Future<void> dismissFirewallWarning() async {
    firewallDismissed = true;
    notifyListeners();
    final prefs=await SharedPreferences.getInstance();
    await prefs.setBool('firewallHintDismissed',true);
  }

  /// 启动时检查到新版本时回调，由 UI 弹更新提示。
  void Function(ReleaseInfo release)? onUpdateAvailable;
  ReleaseInfo? _desktopUpdate;
  ReleaseInfo? get desktopUpdate => _desktopUpdate;

  void dismissDesktopUpdate(ReleaseInfo release) {
    if (_desktopUpdate != release) return;
    _desktopUpdate = null;
    notifyListeners();
  }

  DisplayMode get displayMode => _displayMode;
  bool get isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  List<DiscoveredDevice> get devices {
    final now = DateTime.now();
    return deviceStore.devices.map((trusted) {
      final found = _discovered[trusted.id] ??
          DiscoveredDevice(
              device: trusted,
              host: '',
              port: 0,
              lastSeen: now.subtract(const Duration(days: 1)));
      final remark = deviceStore.remarkOf(trusted.id);
      return remark == null ? found : found.copyWith(name: remark);
    }).toList()
      ..sort((a, b) {
        if (a.online != b.online) return a.online ? -1 : 1;
        return a.device.name.compareTo(b.device.name);
      });
  }

  /// 某台设备现在是否在线。
  bool isOnline(String deviceId) =>
      onlineDevices.any((device) => device.device.id == deviceId);

  /// 手动 / 定时把课表推给一台已配对设备；成功后标记该对端已同步。
  Future<bool> syncScheduleTo(String deviceId) => _syncScheduleTo(deviceId);

  Future<bool> _syncScheduleTo(String deviceId) async {
    if (!pluginRegistry.isAdded('schedule')) return false;
    if (!scheduleStore.isSyncedWith(deviceId)) {
      scheduleStore.beginSync(deviceId);
    }
    try {
      final ok = await transferManager.syncSchedule(deviceId);
      if (ok) await scheduleStore.markSynced(deviceId);
      return ok;
    } finally {
      scheduleStore.endSync(deviceId);
    }
  }

  List<DiscoveredDevice> get onlineDevices => devices
      .where((device) => device.online && device.host.isNotEmpty)
      .toList();

  DiscoveredDevice? endpointFor(String id) => _discovered[id];

  /// 悬浮条红点：已接收但尚未确认复制的文件/文字。
  List<TransferRecord> get pendingReceivedRecords => [
        for (final record in transferManager.records)
          if (record.direction == TransferDirection.receiving &&
              record.status == TransferStatus.completed &&
              !_copiedReceived.contains(record.id) &&
              record.updatedAt.isAfter(_sessionStartedAt) &&
              (record.savePath != null ||
                  (record.isTextRecord && record.textContent != null)))
            record,
      ];

  List<String> get pendingReceivedPaths => [
        for (final record in pendingReceivedRecords)
          if (record.savePath != null) record.savePath!,
      ];

  bool isPendingReceived(TransferRecord record) =>
      pendingReceivedRecords.any((item) => item.id == record.id);

  Future<void> init() async {
    try {
      await restoreFirewallHint();
      await _loadFontScale();
      await draftStore.load();
      await anyConfig.load();
      await phoneRpc.load();
      unawaited(mcpClient.load(autoConnect: Platform.isWindows));
      if (Platform.isWindows && !_disposed) {
        unawaited(goose.start().catchError((Object _)=>goose.close()));
      }
      await anySessions.load();
      if (_disposed) return;
      anyConfig.addListener(notifyListeners);
      final identity = await identityService.load();
      _anyMemory = AnyMemoryStore(localDeviceId: identity.id);
      await _anyMemory!.load();
      try {
        final docs = await getApplicationDocumentsDirectory();
        final workDir = Directory(
            '${docs.path}${Platform.pathSeparator}YuanChuanAnyWorkspace');
        await workDir.create(recursive: true);
        _anyWorkspaceDir = workDir.path;
      } catch (_) {}
      if (_disposed) return;
      await deviceStore.load();
      if (_disposed) return;
      deviceStore.addListener(notifyListeners);
      // 插件：注册表与课表数据都在传输引擎之前就绪，
      // 这样握手回调一建立就能读到正确的课表。
      await pluginRegistry.load();
      if (Platform.isAndroid) {
        final prefs = await SharedPreferences.getInstance();
        const key = 'local_file_drop.mobile.builtin_plugins.v1';
        if (prefs.getBool(key) != true) {
          await pluginRegistry.ensureAdded(const ['remote', 'downloads']);
          await prefs.setBool(key, true);
        }
      }
      if (Platform.isWindows) {
        // 网盘下载 / 远程桌面在电脑端是内置入口，升级后要保持可见。
        await pluginRegistry.ensureAdded(const ['downloads', 'remote']);
      }
      if (_disposed) return;
      pluginRegistry.addListener(notifyListeners);
      _scheduleStore = ScheduleStore(localDeviceId: identity.id);
      await scheduleStore.load();
      if (_disposed) return;
      scheduleStore.addListener(notifyListeners);
      _transferManager = TransferManager(
        identity: identity,
        gateway: gateway,
        deviceStore: deviceStore,
        endpointFor: endpointFor,
        authorize: _authorize,
        authorizeOffer: _handleIncomingOffer,
        onLanContact: _onDiscovered,
        readFavorites: (peer) => chatStore.favoritesFor(peer),
        favoriteMessage: (peer, id) => chatStore.favoriteMessage(peer, id),
        attachFavorite: (peer, id, record) =>
            chatStore.attachFavorite(peer, id, record),
        applyFavorites: (peer, data) => chatStore.mergeFavorites(peer, data),
        onAnyTask: Platform.isWindows ? _acceptAnyTask : null,
        onPhoneRpc: (peerId, req) => phoneRpc.handleRequest(
          req,
          sharedDir: _anyWorkspaceDir ?? Directory.systemTemp.path,
          secrets: anyConfig.activeSecretValues,
        ),
        readSchedule: (peer) => scheduleStore.payload(),
        applySchedule: (peer, data) => scheduleStore.merge(peer, data),
        assistantHistory:anySessions,
        readMemory: (_) => anyMemory.payload(),
        applyMemory: (_, data) => anyMemory.merge(data),
        applyCompositeClipboard: Platform.isWindows
            ? (peer, segments) async {
                final parsed = <ClipboardSegment>[
                  for (final raw in segments)
                    if (ClipboardSegment.fromJson(raw) case final segment?)
                      segment,
                ];
                if (parsed.isEmpty) throw StateError('没有可写入的内容');
                await WindowPresenter.copyCompositeToClipboard(
                  buildCompositeHtmlFragment(parsed),
                  buildCompositePlainText(parsed),
                );
                return '已写入电脑剪贴板';
              }
            : null,
        allowRecent: gateway.isAndroid ? _allowRecent : null,
        sendRecent: gateway.isAndroid
            ? (peer, items) async {
                await chatStore.sendFiles(peer, items);
              }
            : null,
        onPeerAvatar: (id, avatar) =>
            unawaited(deviceStore.setAvatar(id, avatar)),
        // 只给本次授权的手机签发远控口令。
        onRemoteOtp: Platform.isWindows
            ? RemoteDesktopService.instance.requestOtp
            : null,
        onBackgroundMessage: (message) {
          unawaited(gateway.updateBackgroundService(message));
        },
      );
      await transferManager.start();
      if (_disposed) {
        await transferManager.close();
        return;
      }
      transferManager.addListener(notifyListeners);
      // 聊天层挂在传输引擎上：启动后的新接收记录自动入会话。
      _chatStore = ChatStore(transferManager: transferManager);
      await chatStore.load();
      if (_disposed) return;
      chatStore.onFavoritesChanged = _scheduleFavoritesSync;
      autoCopyReceived =
          (await SharedPreferences.getInstance()).getBool(_kAutoCopy) ?? true;
      transferManager.addListener(_onTransfersForAutoCopy);
      // 手机自动同步（剪贴板/下载目录）：仅 Android 生效。
      _autoSync = AutoSyncService(
        chatStore: chatStore,
        gateway: gateway,
        devices: () => devices,
        onlineDevices: () => onlineDevices,
      );
      await autoSync.load();
      if (gateway.isAndroid) {
        await autoSync
            .setClipboardEnabled(autoCopyReceived && autoSync.clipboardEnabled);
        await autoSync
            .setFilesEnabled(autoSync.filesEnabled && autoSync.imagesEnabled);
        await autoSync.setImagesEnabled(autoSync.filesEnabled);
      }
      if (_disposed) return;
      autoSync.start();
      addListener(_onAutoSyncTick);
      _onAutoSyncTick();
      _discovery = DiscoveryService(
        identity: identity,
        port: transferManager.serverPort!,
        onDevice: _onDiscovered,
        isPaired: (device) =>
            deviceStore.byId(device.id)?.publicKey == device.publicKey,
      );
      await _discovery!.start();
      if (_disposed) {
        await _discovery?.close();
        return;
      }
      _onlineTimer = Timer.periodic(const Duration(seconds: 2), (timer) {
        // 手机也能主动补齐。错开轮询周期，避免两端同时拨号持续冲突。
        if ((Platform.isWindows && timer.tick % 5 == 1) ||
            (Platform.isAndroid && timer.tick % 7 == 3)) {
          for (final peer in onlineDevices) {
            final windowsPeer = peer.device.platform == 'windows';
            if (Platform.isAndroid ? windowsPeer : !windowsPeer) {
              unawaited(transferManager.syncFavorites(peer.device.id));
            }
          }
        }
        // 课表同步两端都主动发起（Android 没有 Windows 那套 5 秒轮询），
        // 且只在该对端还没拿到当前版本时发起，避免每次轮询都建连。
        // 本机还没有任何课表版本时不自找建连：有内容的那一端会推过来。
        if (timer.tick % 5 == 3 &&
            pluginRegistry.isAdded('schedule') &&
            scheduleStore.revision.isNotEmpty) {
          for (final peer in onlineDevices) {
            if (scheduleStore.isSyncedWith(peer.device.id)) continue;
            unawaited(_syncScheduleTo(peer.device.id));
          }
        }
        if (timer.tick % 3 == 1 && anySessions.hasHistory) {
          for(final peer in onlineDevices){
            unawaited(transferManager.syncAssistantHistory(peer.device.id));
          }
        }
        if (timer.tick % 8 == 2 && anyMemory.activeEntries.isNotEmpty) {
          for (final peer in onlineDevices) {
            unawaited(transferManager.syncMemory(peer.device.id));
          }
        }
        if (timer.tick % 5 == 0) {
          for (final endpoint in _discovered.values.toList()) {
            if (!endpoint.online &&
                endpoint.host.isNotEmpty &&
                DateTime.now().difference(endpoint.lastSeen) <
                    const Duration(minutes: 10) &&
                deviceStore.byId(endpoint.device.id) != null) {
              unawaited(transferManager.probeLan(endpoint));
            }
          }
        }
        _syncTrayIcon();
        // 仅刷新在线状态；保留配对时的地址，广播暂时不可用时仍可尝试直连。
        notifyListeners();
      });
      if (gateway.isAndroid) {
        await gateway.requestNotificationPermission();
        await gateway.startBackgroundService();
      }
      if (isDesktop) {
        await WindowPresenter.init();
        await setDisplayMode(
          DisplayMode.full,
          restorePosition: true,
        );
        // 系统托盘：拦截关闭改为隐藏，托盘可恢复/切小窗/退出。
        WindowPresenter.onCloseRequested = () => unawaited(hideToTray());
        await WindowPresenter.setPreventClose(true);
        final lightTaskbar = await TrayService.instance.isTaskbarLight();
        _lastTaskbarLight = lightTaskbar;
        await TrayService.instance.start(
          _onTrayEvent,
          tooltip: '原传',
          iconPath: _trayIconPath(lightTaskbar: lightTaskbar),
        );
        await _loadHotkeys();
        TrayService.instance.watchClipboard();
        // 远程桌面只设置主机名，保持手动开启。
        RemoteDesktopService.instance.hostName = identity.name;
        await RemoteDesktopService.instance.loadPrefs();
        if (!_disposed) unawaited(RemoteDesktopService.instance.warmUp());
        if (_startSilent) {
          // 开机静默启动：只留托盘图标，不显示窗口。
          await WindowPresenter.hideToTray();
        }
      }
      if (_disposed) return;
      _lifecycle = AppLifecycleListener(
        onResume: () {
          unawaited(_discovery?.announce());
          for (final endpoint in _discovered.values.toList()) {
            if (!endpoint.online &&
                endpoint.host.isNotEmpty &&
                deviceStore.byId(endpoint.device.id) != null) {
              unawaited(transferManager.probeLan(endpoint));
            }
          }
        },
        onInactive: isDesktop ? onAppBackground : null,
        onHide: () {
          if (isDesktop) onAppBackground();
          unawaited(flushPending());
        },
      );
      initialized = true;
      // Windows 入站防火墙自检：只读检测，结果在设备页以横幅提示，不弹窗。
      if (Platform.isWindows) unawaited(checkFirewall());
      // 后台静默检查更新（6 小时节流，失败无感）。
      unawaited(_autoCheckUpdate());
    } catch (error) {
      startupError = '$error';
    }
    if (!_disposed) notifyListeners();
  }

  void _onAutoSyncTick() {
    // 设备/在线状态变化时补传断连积压（空队列时是廉价 no-op）。
    if (deviceStore.devices.length == 1 && autoSync.preferredTargetId == null) {
      unawaited(autoSync.setPreferredTargetId(deviceStore.devices.single.id));
    }
    if (gateway.isAndroid) unawaited(autoSync.flushBacklog());
  }

  Future<void> setSyncClipboard(bool value) async {
    await autoSync.setClipboardEnabled(value);
    await setAutoCopyReceived(value);
    notifyListeners();
  }

  Future<void> setSyncImages(bool value) async {
    await autoSync.setImagesEnabled(value);
    notifyListeners();
  }

  Future<void> setSyncFiles(bool value) async {
    await autoSync.setImagesEnabled(value);
    await autoSync.setFilesEnabled(value);
    notifyListeners();
  }

  Future<void> setSyncTargetDevice(String? deviceId) async {
    await autoSync.setPreferredTargetId(deviceId);
    notifyListeners();
  }

  bool get desktopPinned => WindowPresenter.pinned;

  Future<void> toggleDesktopPinned() async {
    if (!isDesktop) return;
    await WindowPresenter.setPinned(!WindowPresenter.pinned);
    notifyListeners();
  }

  Future<void> setDisplayMode(DisplayMode mode,
      {bool restorePosition = false}) async {
    if (isDesktop) {
      // 已经是该形态时不重复重建标题栏/尺寸，只把窗口带回前台。
      if (initialized && mode == _displayMode) {
        await WindowPresenter.showAndFocus();
        return;
      }
      await WindowPresenter.applyMode(
        mode,
        // 回到主窗始终恢复完整尺寸；小窗保留用户调整过的尺寸。
        restorePosition: restorePosition || mode == DisplayMode.full,
      );
    }
    _displayMode = mode;
    notifyListeners();
  }

  Future<void> _loadFontScale() async {
    final preferences = await SharedPreferences.getInstance();
    if (_disposed) return;
    final family = preferences.getString(_fontFamilyKey) ?? defaultFontFamily;
    fontFamilyNotifier.value = family == '' ? null : family;
    final savedMode = preferences.getString(_themeModeKey);
    themeModeNotifier.value = ThemeMode.values.firstWhere(
        (mode) => mode.name == savedMode,
        orElse: () => ThemeMode.system);
    WindowPresenter.themeOverride = switch (themeModeNotifier.value) {
      ThemeMode.dark => ui.Brightness.dark,
      ThemeMode.light => ui.Brightness.light,
      ThemeMode.system => null,
    };
    selfAvatar = preferences.getString(_avatarKey);
    SecureChannel.localAvatar = selfAvatar;
    final saved = preferences.getDouble(_scaleKey);
    final value = saved ??
        (Platform.isAndroid
            ? (preferences.getDouble(_fontScaleKey) ?? 0.9) / 0.9
            : defaultFontScale);
    fontScaleNotifier.value = value.clamp(0.85, Platform.isAndroid ? 1.6 : 1.4);
    if (saved == null && Platform.isAndroid) {
      await preferences.setDouble(_scaleKey, fontScale);
    }
    final savedUiScale = preferences.getDouble(_uiScaleKey) ?? defaultUiScale;
    uiScaleNotifier.value = savedUiScale.clamp(0.85, 1.5).toDouble();
    autoZoomOnMaximizeNotifier.value =
        preferences.getBool(_autoZoomOnMaximizeKey) ?? true;
    _askBeforeReceive = preferences.getBool(_askReceiveKey) ?? false;
    final rawMessageSound = preferences.getString(_messageSoundKey);
    final rawTodoSound = preferences.getString(_todoSoundKey);
    messageSound = normalizeSoundId(rawMessageSound);
    todoSound = normalizeSoundId(rawTodoSound);
    SoundService.todoSoundId = todoSound;
    if (rawMessageSound != messageSound) {
      await preferences.setString(_messageSoundKey, messageSound);
    }
    if (rawTodoSound != todoSound) {
      await preferences.setString(_todoSoundKey, todoSound);
    }
    if (gateway.isAndroid) {
      unawaited(gateway.setTodoSound(todoSound));
    }
    _recentAlwaysAllowAll =
        preferences.getBool(_recentAlwaysAllowAllKey) ?? false;
    _recentAlwaysAllow.clear();
    final rawRecent = preferences.getString(_recentAlwaysAllowKey);
    if (rawRecent != null) {
      try {
        final decoded = jsonDecode(rawRecent);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (k is String && v is String && k.isNotEmpty && v.isNotEmpty) {
              _recentAlwaysAllow[k] = v;
            }
          });
        }
      } catch (_) {}
    }
  }

  int get recentAlwaysAllowedCount => _recentAlwaysAllow.entries
      .where((e) => deviceStore.byId(e.key)?.publicKey == e.value)
      .length;

  bool get recentAlwaysAllowEnabled =>
      _recentAlwaysAllowAll || recentAlwaysAllowedCount > 0;

  bool isRecentAlwaysAllowed(TrustedDevice peer) =>
      _recentAlwaysAllowAll ||
      (_recentAlwaysAllow[peer.id] == peer.publicKey &&
          deviceStore.byId(peer.id)?.publicKey == peer.publicKey);

  Future<void> setRecentAlwaysAllowEnabled(bool enabled) async {
    _recentAlwaysAllowAll = enabled;
    if (enabled) {
      for (final device in deviceStore.devices) {
        _recentAlwaysAllow[device.id] = device.publicKey;
      }
    } else {
      _recentAlwaysAllow.clear();
    }
    notifyListeners();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(_recentAlwaysAllowAllKey, enabled);
    if (enabled) {
      await preferences.setString(
          _recentAlwaysAllowKey, jsonEncode(_recentAlwaysAllow));
    } else {
      await preferences.remove(_recentAlwaysAllowKey);
    }
  }

  Future<void> setRecentAlwaysAllow(TrustedDevice peer, bool allow) async {
    if (allow) {
      _recentAlwaysAllow[peer.id] = peer.publicKey;
    } else {
      _recentAlwaysAllow.remove(peer.id);
    }
    notifyListeners();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
        _recentAlwaysAllowKey, jsonEncode(_recentAlwaysAllow));
  }

  Future<void> clearRecentAlwaysAllow() async {
    if (_recentAlwaysAllow.isEmpty) return;
    _recentAlwaysAllow.clear();
    notifyListeners();
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_recentAlwaysAllowKey);
  }

  /// 接收前询问开关：开启后每个新会话首个文件弹窗确认。
  Future<void> setAskBeforeReceive(bool value) async {
    _askBeforeReceive = value;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(_askReceiveKey, value);
    notifyListeners();
  }

  /// 接收确认回调（Quick Share 精华）：询问模式下弹窗，60 秒未回应自动拒绝。
  bool _recentPrompt = false;

  Future<bool> _allowRecent(TrustedDevice peer) async {
    if (!_disposed && isRecentAlwaysAllowed(peer)) return true;
    final navigator = navigatorKey.currentState;
    if (_recentPrompt || navigator == null || _disposed) return false;
    _recentPrompt = true;
    final route = DialogRoute<String>(
      context: navigator.context,
      builder: (ctx) => AlertDialog(
        title: const Text('共享「最新」？'),
        content: Text(
          '允许 ${peer.name} 查看最近一小时的文件名、时间和大小，并取回选中的文件？'
          '选择“始终允许”后，以后该电脑可直接查看，可在设置中随时取消。60 秒内未确认将自动拒绝。',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'deny'),
              child: const Text('拒绝')),
          OutlinedButton(
              onPressed: () => Navigator.pop(ctx, 'once'),
              child: const Text('允许一次')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, 'always'),
              child: const Text('始终允许')),
        ],
      ),
    );
    final timeout = Timer(const Duration(seconds: 60), () {
      if (route.isActive) navigator.removeRoute(route);
    });
    try {
      final choice = await navigator.push(route);
      if (_disposed || deviceStore.byId(peer.id)?.publicKey != peer.publicKey) {
        return false;
      }
      if (choice == 'always') {
        await setRecentAlwaysAllow(peer, true);
        return true;
      }
      return choice == 'once';
    } finally {
      timeout.cancel();
      _recentPrompt = false;
    }
  }

  /// 接收确认回调（Quick Share 精华）：询问模式下每个新会话首个文件弹窗确认。
  Future<bool> _handleIncomingOffer(IncomingOffer offer) async {
    if (!_askBeforeReceive) return true;
    final request = ConsentRequest(offer);
    pendingConsents.add(request);
    notifyListeners();
    unawaited(gateway
        .updateBackgroundService('待确认：${offer.peerName} 想发来${offer.summary}'));
    final navigator = navigatorKey.currentState;
    if (navigator != null) {
      unawaited(_presentConsentDialog(request, navigator));
    }
    bool granted;
    try {
      granted = await request.completer.future
          .timeout(const Duration(seconds: 60), onTimeout: () => false);
    } finally {
      pendingConsents.remove(request);
      notifyListeners();
    }
    unawaited(gateway.updateBackgroundService('等待传输'));
    return granted;
  }

  Future<void> _presentConsentDialog(
    ConsentRequest request,
    NavigatorState navigator,
  ) async {
    final granted = await showDialog<bool>(
      context: navigator.context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('接收请求'),
        content: Text(
            '${request.offer.peerName} 想发来${request.offer.summary}，是否接收？\n\n'
            '60 秒内不回应将自动拒绝。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('拒绝'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('接收'),
          ),
        ],
      ),
    );
    if (granted != null && !request.completer.isCompleted) {
      request.completer.complete(granted);
    }
  }

  /// 弹窗/横幅对确认请求的答复入口。
  void answerConsent(String id, bool granted) {
    for (final request in pendingConsents) {
      if (request.id == id && !request.completer.isCompleted) {
        request.completer.complete(granted);
      }
    }
    notifyListeners();
  }

  /// 调整原传界面字体大小，立即生效并记住。
  Future<void> setFontScale(double value) async {
    final clamped =
        value.clamp(0.85, Platform.isAndroid ? 1.6 : 1.4).toDouble();
    fontScaleNotifier.value = clamped;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setDouble(_scaleKey, clamped);
  }

  /// 调整桌面端整体界面与弹窗缩放比例，立即生效并记住。
  Future<void> setUiScale(double value) async {
    final clamped = value.clamp(0.85, 1.5).toDouble();
    final snapped = (clamped * 20).round() / 20.0;
    uiScaleNotifier.value = snapped;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setDouble(_uiScaleKey, snapped);
  }

  Future<void> stepUiScale(double delta) => setUiScale(uiScale + delta);

  Future<void> setAutoZoomOnMaximize(bool value) async {
    autoZoomOnMaximizeNotifier.value = value;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(_autoZoomOnMaximizeKey, value);
  }

  Future<void> _autoCheckUpdate() async {
    try {
      final release = await UpdateService.check();
      if (release == null || await UpdateService.isSkipped(release.version)) {
        return;
      }
      if (isDesktop) {
        _desktopUpdate = release;
        notifyListeners();
      } else {
        onUpdateAvailable?.call(release);
      }
    } catch (_) {
      // 更新检查失败不影响正常使用。
    }
  }

  Timer? _favoritesSyncTimer;

  void _scheduleFavoritesSync() {
    _favoritesSyncTimer?.cancel();
    _favoritesSyncTimer = Timer(const Duration(milliseconds: 500), () {
      if (_disposed || !initialized) return;
      for (final peer in onlineDevices) {
        unawaited(transferManager.syncFavorites(peer.device.id));
      }
    });
  }

  /// 托盘图标路径：按任务栏深浅自动选择单色图标（浅色任务栏用深色线条，
  /// 深色任务栏用纯白线条），优先用安装目录旁的 ico，开发时回退到 assets。
  String? _trayIconPath({bool? lightTaskbar}) {
    if (!Platform.isWindows) return null;
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final primary = lightTaskbar == null
        ? 'tray_icon.ico'
        : TrayService.selectTrayIconName(taskbarLight: lightTaskbar);
    for (final name in <String>[primary, 'tray_icon.ico']) {
      final candidates = <String>[
        '$exeDir${Platform.pathSeparator}$name',
        '${Directory.current.path}${Platform.pathSeparator}assets${Platform.pathSeparator}$name',
      ];
      for (final path in candidates) {
        if (File(path).existsSync()) return path;
      }
    }
    return null;
  }

  Future<void> _refreshTrayThemeIcon({bool force = false}) async {
    if (!Platform.isWindows) return;
    final lightTaskbar = await TrayService.instance.isTaskbarLight();
    if (!force && _lastTaskbarLight == lightTaskbar) return;
    _lastTaskbarLight = lightTaskbar;
    final path = _trayIconPath(lightTaskbar: lightTaskbar);
    if (path != null) TrayService.instance.setIcon(path);
  }

  /// 托盘事件：显示主界面 / 悬浮小窗 / 退出。
  void _onTrayEvent(String event) {
    switch (event) {
      case 'open':
        unawaited(showFromTray(DisplayMode.full));
        break;
      case 'panel':
        unawaited(showFromTray(DisplayMode.panel));
        break;
      case 'exit':
        unawaited(exitApp());
        break;
      case 'screenshot':
        unawaited(captureAndSendScreenshot());
        break;
      case 'clipboard':
        _onClipboardChanged();
        if (Platform.isWindows && hasAutoSync && autoSync.desktopClipboardOptIn) {
          unawaited(autoSync.pollClipboard());
        }
        break;
      case 'theme':
        unawaited(_refreshTrayThemeIcon(force: true));
        break;
    }
  }

  /// 点窗口 X：隐藏到托盘，服务继续运行。
  Future<void> hideToTray() async {
    if (!isDesktop) return;
    await WindowPresenter.hideToTray();
  }

  /// 从托盘恢复窗口并显示。
  Future<void> showFromTray([DisplayMode mode = DisplayMode.full]) async {
    if (!isDesktop) return;
    if (mode == _displayMode) {
      await WindowPresenter.showAndFocus();
    } else {
      await setDisplayMode(mode, restorePosition: mode == DisplayMode.full);
    }
    notifyListeners();
  }

  Future<void> flushPending() async {
    if (!initialized) return;
    try {
      await Future.wait([
        chatStore.flush(),
        transferManager.historyStore.flush(),
        if (isDesktop) NetdiskDownloader.instance.flush(),
      ]);
    } catch (error) {
      debugPrint('保存未完成：$error');
    }
  }

  /// 真正退出：托盘与窗口销毁各留 1 秒保底超时，随后硬退出进程。
  /// exit(0) 由操作系统回收全部监听端口与 UDP 套接字；此前任何一步
  /// 卡住（插件无响应、窗口销毁挂起）都不允许挡住退出。
  Future<void> exitApp() async {
    RemoteDesktopService.instance.stop();
    // 保底：无论退出链路卡在哪一步，3 秒后强制结束进程；原生端再兜一层。
    TrayService.instance.armExitFallback();
    Timer(const Duration(seconds: 3), () => exit(0));
    await goose.close();
    await flushPending()
        .timeout(const Duration(milliseconds: 1600), onTimeout: () {});
    try {
      if (isDesktop) {
        unawaited(TrayService.instance.stop());
        await WindowPresenter.forceClose()
            .timeout(const Duration(seconds: 1), onTimeout: () {});
      }
      dispose();
    } catch (_) {
      // 退出链路上的任何异常都不能阻止 exit(0)。
    }
    exit(0);
  }

  Future<bool> copyPendingReceivedToClipboard() async {
    final records = pendingReceivedRecords;
    if (records.isEmpty) return false;
    final files = [
      for (final record in records)
        if (record.savePath != null) record.savePath!,
    ];
    if (files.isNotEmpty) {
      await WindowPresenter.copyFilesToClipboard(files);
    } else if (records.length == 1 && records.single.textContent != null) {
      await Clipboard.setData(ClipboardData(text: records.single.textContent!));
    } else {
      final text = [
        for (final record in records)
          if (record.textContent != null) record.textContent!,
      ].join('\n\n');
      await Clipboard.setData(ClipboardData(text: text));
    }
    _copiedReceived.addAll(records.map((record) => record.id));
    notifyListeners();
    return true;
  }

  /// 用户点击“确认接收”：文件复制为可在资源管理器粘贴的文件，
  /// 文字写入系统剪贴板；随后清除该条目的红点。
  Future<bool> confirmReceived(TransferRecord record) async {
    if (record.direction != TransferDirection.receiving ||
        record.status != TransferStatus.completed) {
      return false;
    }
    if (record.isTextRecord) {
      final text = record.textContent;
      if (text == null) {
        throw StateError('这条文字来自上次运行，正文未保留，请让对端重新发送');
      }
      await Clipboard.setData(ClipboardData(text: text));
    } else if (record.savePath != null) {
      await WindowPresenter.copyFilesToClipboard([record.savePath!]);
    } else {
      return false;
    }
    _copiedReceived.add(record.id);
    notifyListeners();
    return true;
  }

  void _onDiscovered(DiscoveredDevice discovered) {
    final trusted = deviceStore.byId(discovered.device.id);
    if (trusted == null || trusted.publicKey != discovered.device.publicKey) {
      // 反向配对用：记住广播里见过但尚未配对的设备地址。
      if (trusted == null &&
          discovered.host.isNotEmpty &&
          discovered.port > 0) {
        _unpairedSeen[discovered.device.id] = discovered;
      }
      return;
    }
    final platform = discovered.device.platform != 'unknown'
        ? discovered.device.platform
        : trusted.platform;
    final mergedDevice = discovered.device.copyWith(platform: platform);
    _discovered[discovered.device.id] = DiscoveredDevice(
      device: mergedDevice,
      host: discovered.host,
      port: discovered.port,
      lastSeen: discovered.lastSeen,
    );
    if (discovered.host.isNotEmpty) {
      _discovery?.rememberPeer(discovered.host);
    }
    if (trusted.name != mergedDevice.name ||
        trusted.platform != mergedDevice.platform) {
      unawaited(deviceStore.addOrUpdate(mergedDevice));
    }
    // 对方上线：把本机头像单独补发一次（每次运行、每台设备只发一次）。
    if (selfAvatar != null && discovered.host.isNotEmpty) {
      _pushAvatarTo(discovered.device.id);
    }
    notifyListeners();
  }

  Future<bool> _authorize(HelloMessage hello) async {
    final ok = await _authorizeInner(hello);
    if (ok) _savePeerAvatar(hello.deviceId, hello.avatar);
    return ok;
  }

  Future<bool> _authorizeInner(HelloMessage hello) async {
    final trusted = deviceStore.byId(hello.deviceId);
    if (trusted != null) {
      if (trusted.publicKey != base64Encode(hello.publicKey)) return false;
      await deviceStore.addOrUpdate(TrustedDevice(
        id: hello.deviceId,
        name: hello.name,
        publicKey: trusted.publicKey,
        platform: trusted.platform == 'unknown'
            ? (isDesktop ? 'mobile' : 'windows')
            : trusted.platform,
      ));
      return true;
    }
    final expires = _pairingExpires;
    if (_pairingTokens.isEmpty ||
        expires == null ||
        DateTime.now().isAfter(expires)) {
      return false;
    }
    final token = hello.pairingToken;
    if (token == null || !_pairingTokens.contains(token)) return false;

    // 6 位设备码：必须人工确认，把「这个公钥」绑进配对结果；
    // 确认后该码作废，陌生人无法在同一窗口再抢先完成配对。
    final isDeviceCode = RegExp(r'^\d{6}$').hasMatch(token);
    if (!isDeviceCode) {
      // 二维码令牌同样单次有效：hello 明文发送，同网旁观者或中继可截获令牌，
      // 用过即作废（在任何 await 之前），避免 5 分钟窗口内被重放静默配对。
      _pairingTokens.remove(token);
    }
    if (isDeviceCode) {
      final confirmed = await _confirmDeviceCodePairing(hello);
      if (!confirmed) return false;
      _pairingTokens.remove(token);
    }

    await deviceStore.addOrUpdate(TrustedDevice(
      id: hello.deviceId,
      name: hello.name,
      publicKey: base64Encode(hello.publicKey),
      platform: isDesktop ? 'mobile' : 'windows',
    ));
    notifyListeners();
    return true;
  }

  Future<bool> _confirmDeviceCodePairing(HelloMessage hello) async {
    final request = PairingConfirmRequest(hello);
    pendingPairingConfirms.add(request);
    notifyListeners();
    final navigator = navigatorKey.currentState;
    if (navigator != null) {
      unawaited(_presentPairingConfirmDialog(request, navigator));
    }
    try {
      return await request.completer.future.timeout(
        const Duration(seconds: 90),
        onTimeout: () => false,
      );
    } finally {
      pendingPairingConfirms.remove(request);
      notifyListeners();
    }
  }

  Future<void> _presentPairingConfirmDialog(
    PairingConfirmRequest request,
    NavigatorState navigator,
  ) async {
    final granted = await showDialog<bool>(
      context: navigator.context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('确认配对'),
        content: Text(
          '设备「${request.hello.name}」正在用设备码请求配对。\n'
          '密钥指纹：${request.fingerprint}\n\n'
          '请确认这是你的设备后再允许；陌生人即使猜中设备码也无法在未确认时完成配对。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('拒绝'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('允许并绑定'),
          ),
        ],
      ),
    );
    if (!request.completer.isCompleted) {
      request.completer.complete(granted == true);
    }
  }

  void resolvePairingConfirm(String id, bool allowed) {
    for (final request in pendingPairingConfirms) {
      if (request.id == id && !request.completer.isCompleted) {
        request.completer.complete(allowed);
        break;
      }
    }
  }

  /// 生成一次配对会话：二维码载荷（仅局域网候选地址）+ 6 位设备码。
  /// 两种方式在 5 分钟内都有效，任一成功即完成配对。
  Future<PairingOffer> beginPairing() async {
    final identity = identityService.identity;
    _pairingTokens
      ..clear()
      ..add(randomId(32))
      ..add(_generateDeviceCode());
    _pairingExpires = DateTime.now().add(const Duration(minutes: 5));
    final hosts = await localIPv4Addresses();
    final payload = jsonEncode({
      'app': 'LocalFileDrop',
      'version': 3,
      'id': identity.id,
      'name': identity.name,
      'publicKey': identity.publicKeyBase64,
      'platform': Platform.operatingSystem,
      'hosts': hosts,
      // 旧版本客户端只读 host 字段，保留兼容。
      'host': hosts.first,
      'port': transferManager.serverPort,
      'token': _pairingTokens.first,
      'expires': _pairingExpires!.toIso8601String(),
    });
    return PairingOffer(
      qrPayload: payload,
      deviceCode: _pairingTokens.last,
      hosts: hosts,
      port: transferManager.serverPort ?? 0,
      relay: null,
    );
  }

  String _generateDeviceCode() {
    return (Random.secure().nextInt(900000) + 100000).toString();
  }

  Future<void> pairFromQr(String raw) => _pairFromPayload(raw);

  /// 反向配对（PairDrop 精华）：对端（手机）显示 6 位设备码，本机凭码在局域网内配对。
  Future<void> pairByCodeOnly(String code) async {
    final trimmed = code.trim();
    if (trimmed.length != 6 || int.tryParse(trimmed) == null) {
      throw const FormatException('设备码是 6 位数字');
    }
    final now = DateTime.now();
    _unpairedSeen.removeWhere(
        (_, device) => now.difference(device.lastSeen).inMinutes > 10);
    final hosts = <String>[
      for (final device in _unpairedSeen.values)
        if (device.port > 0 && device.host.isNotEmpty) device.host,
    ];
    final port = hosts.isEmpty ? transferPort : _unpairedSeen.values.first.port;
    if (hosts.isEmpty) {
      hosts.addAll(await _scanSubnetFor(port));
    }
    if (hosts.isEmpty) {
      throw const FormatException('当前局域网/热点未找到设备，请确认两台设备在同一网络');
    }
    await _establishPairing(
      hosts: hosts.toSet().toList(),
      port: port,
      token: trimmed,
      expectedDeviceId: null,
      expectedPublicKey: null,
    );
  }

  Future<void> pairWithCode(
    String host,
    int port,
    String code,
  ) async {
    final trimmedHost = host.trim();
    final trimmedCode = code.trim();
    if (port <= 0 || port > 65535) {
      throw const FormatException('端口无效（应为 1-65535）');
    }
    // IP 留空：自动找。先用广播里见过的设备，再把本机所在网段扫一遍端口。
    final autoHosts = <String>[];
    if (trimmedHost.isEmpty) {
      for (final device in _unpairedSeen.values) {
        if (device.host.isNotEmpty) autoHosts.add(device.host);
      }
      autoHosts.addAll(await _scanSubnetFor(port));
    }
    if (trimmedHost.isEmpty && autoHosts.isEmpty) {
      throw const FormatException('当前网络里没找到电脑，请手动填写电脑 IP');
    }
    if (trimmedCode.length != 6 || int.tryParse(trimmedCode) == null) {
      throw const FormatException('设备码是 6 位数字');
    }
    await _establishPairing(
      hosts: trimmedHost.isEmpty ? autoHosts.toSet().toList() : [trimmedHost],
      port: port,
      token: trimmedCode,
      expectedDeviceId: null,
      expectedPublicKey: null,
    );
  }

  /// 扫一遍本机所在的每个 /24 网段，找开着 [port] 的地址（热点、校园网都适用）。
  /// 并发 64 个、每个等 350ms，一个网段大约 2 秒。
  Future<List<String>> _scanSubnetFor(int port) async {
    final found = <String>[];
    List<String> mine;
    try {
      mine = await localIPv4Addresses();
    } catch (_) {
      return found;
    }
    for (final self in mine.take(3)) {
      final parts = self.split('.');
      if (parts.length != 4) continue;
      final prefix = '${parts[0]}.${parts[1]}.${parts[2]}.';
      final targets = [
        for (var i = 1; i < 255; i++)
          if ('$prefix$i' != self) '$prefix$i'
      ];
      for (var start = 0; start < targets.length; start += 64) {
        final batch = targets.skip(start).take(64);
        await Future.wait(batch.map((host) async {
          try {
            final socket = await Socket.connect(host, port,
                timeout: const Duration(milliseconds: 350));
            socket.destroy();
            found.add(host);
          } catch (_) {}
        }));
        if (found.isNotEmpty) return found;
      }
    }
    return found;
  }

  Future<void> _pairFromPayload(String raw) async {
    final payload = jsonDecode(raw) as Map<String, dynamic>;
    if (payload['app'] != 'LocalFileDrop') {
      throw const FormatException('这不是“原传”的配对二维码');
    }
    if (payload['version'] != 1 &&
        payload['version'] != 2 &&
        payload['version'] != 3) {
      throw const FormatException('二维码版本过旧，请在电脑上重新生成');
    }
    final expires = DateTime.parse(payload['expires'] as String);
    if (DateTime.now().isAfter(expires)) {
      throw const FormatException('二维码已过期，请在电脑上重新生成');
    }
    final device = TrustedDevice(
      id: payload['id'] as String,
      name: payload['name'] as String,
      publicKey: payload['publicKey'] as String,
      platform: payload['platform'] as String? ?? 'windows',
    );
    if (device.id == identityService.identity.id) {
      throw const FormatException('不能与本机配对');
    }
    final port = (payload['port'] as num).toInt();
    final hosts = <String>[
      if (payload['hosts'] is List)
        for (final value in (payload['hosts'] as List))
          if (value is String) value,
      if (payload['host'] is String) payload['host'] as String,
    ];
    if (hosts.isEmpty) {
      throw const FormatException('二维码中没有可用地址');
    }
    await _establishPairing(
      hosts: hosts,
      port: port,
      token: payload['token'] as String,
      expectedDeviceId: device.id,
      expectedPublicKey: base64Decode(device.publicKey),
    );
  }

  /// 局域网/热点直连配对：并发尝试所有候选 IP，谁先握手成功用谁。
  Future<void> _establishPairing({
    required List<String> hosts,
    required int port,
    required String token,
    required String? expectedDeviceId,
    required List<int>? expectedPublicKey,
  }) async {
    final uniqueHosts = hosts.toSet().toList();
    const directTimeout = 5;
    final attempts = <Future<bool>>[
      for (final host in uniqueHosts)
        _attemptHost(
          host,
          port,
          token,
          expectedDeviceId,
          expectedPublicKey,
          directTimeout,
        ),
    ];
    if (attempts.isEmpty) {
      throw const SocketException(
        '没有可用的局域网 IP，请确认两台设备在同一 Wi-Fi 或热点下。',
      );
    }
    final completer = Completer<bool>();
    var remaining = attempts.length;
    for (final attempt in attempts) {
      unawaited(attempt.then((ok) {
        if (ok && !completer.isCompleted) {
          completer.complete(true);
        } else {
          remaining--;
          if (remaining == 0 && !completer.isCompleted) {
            completer.complete(false);
          }
        }
      }));
    }
    final ok = await completer.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () => false,
    );
    if (ok) return;
    throw SocketException(
      '配对失败：直连 ${uniqueHosts.join('、')}:$port 失败'
      '（请确认两边在同一 Wi-Fi / 热点，且电脑防火墙已放行）。',
    );
  }

  Future<bool> _attemptHost(
    String host,
    int port,
    String token,
    String? expectedDeviceId,
    List<int>? expectedPublicKey,
    int timeoutSeconds,
  ) async {
    Socket? socket;
    SecureChannel? channel;
    try {
      socket = await Socket.connect(
        host,
        port,
        timeout: Duration(seconds: timeoutSeconds),
      );
      channel = await SecureChannel.connect(
        socket,
        identity: identityService.identity,
        pairingToken: token,
        expectedDeviceId: expectedDeviceId,
        expectedPublicKey: expectedPublicKey,
      );
      await _registerPeer(channel, host, port);
      return true;
    } catch (_) {
      return false;
    } finally {
      try {
        await channel?.close();
      } catch (_) {}
      if (channel == null) {
        try {
          await socket?.close();
        } catch (_) {}
      }
    }
  }

  /// 握手成功后钉住对端身份并记录地址。
  Future<void> _registerPeer(
    SecureChannel channel,
    String host,
    int port,
  ) async {
    final trusted = TrustedDevice(
      id: channel.peerId,
      name: channel.peerName,
      publicKey: base64Encode(channel.peerPublicKey),
      platform: deviceStore.byId(channel.peerId)?.platform ??
          (isDesktop ? 'mobile' : 'windows'),
    );
    await deviceStore.addOrUpdate(trusted);
    _savePeerAvatar(channel.peerId, channel.peerAvatar);
    if (host.isNotEmpty) {
      _discovered[channel.peerId] = DiscoveredDevice(
        device: trusted,
        host: host,
        port: port,
        lastSeen: DateTime.now(),
      );
    }
    notifyListeners();
  }

  void probeDevice(String deviceId) {
    final endpoint = endpointFor(deviceId);
    if (endpoint != null &&
        !endpoint.online &&
        endpoint.host.isNotEmpty &&
        deviceStore.byId(deviceId) != null) {
      unawaited(transferManager.probeLan(endpoint));
      unawaited(_discovery?.announce());
    }
  }

  Future<void> sendFiles(DiscoveredDevice device) async {
    probeDevice(device.device.id);
    final items = await gateway.pickFiles();
    if (items.isEmpty) return;
    unawaited(transferManager.sendItems(items, device));
  }

  Future<void> sendImages(DiscoveredDevice device) async {
    probeDevice(device.device.id);
    final items = await gateway.pickImages();
    if (items.isEmpty) return;
    unawaited(transferManager.sendItems(items, device));
  }

  Future<void> sendFolder(DiscoveredDevice device) async {
    probeDevice(device.device.id);
    final items = await gateway.pickFolder();
    if (items.isEmpty) return;
    unawaited(transferManager.sendItems(items, device));
  }

  /// 发送任意长度文字，走与文件相同的加密分块通道。
  Future<void> sendText(DiscoveredDevice device, String text) async {
    if (text.isEmpty) return;
    probeDevice(device.device.id);
    await transferManager.sendText(text, device);
  }

  /// 悬浮条/小窗拖入文件后直接发送。
  Future<void> sendDroppedPaths(
      DiscoveredDevice device, List<String> paths) async {
    probeDevice(device.device.id);
    final items = await gateway.itemsFromPaths(paths);
    if (items.isEmpty) return;
    unawaited(transferManager.sendItems(items, device));
  }

  Future<void> removeDevice(String id) async {
    if (RemoteDesktopService.instance.allowedDevice == id) {
      RemoteDesktopService.instance.stop();
    }
    await deviceStore.remove(id);
    _discovered.remove(id);
    if (_recentAlwaysAllow.remove(id) != null) {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(
          _recentAlwaysAllowKey, jsonEncode(_recentAlwaysAllow));
    }
    notifyListeners();
  }

  Future<void> renameDevice(String name) async {
    await identityService.rename(name);
    if (isDesktop) {
      RemoteDesktopService.instance.hostName = identityService.identity.name;
    }
    await _discovery?.announce();
    notifyListeners();
  }

  @override
  void dispose() {
    RemoteDesktopService.instance.stop();
    if (_disposed) return;
    _disposed = true;
    deviceStore.removeListener(notifyListeners);
    _transferManager?.removeListener(notifyListeners);
    _onlineTimer?.cancel();
    _favoritesSyncTimer?.cancel();
    unawaited(goose.close());
    _lifecycle?.dispose();
    _copyTimer?.cancel();
    _transferManager?.removeListener(_onTransfersForAutoCopy);
    if (isDesktop) {
      WindowPresenter.onCloseRequested = null;
      TrayService.instance.stop();
    }
    _chatStore?.dispose();
    draftStore.dispose();
    anyConfig.removeListener(notifyListeners);
    anyConfig.dispose();
    stopAnyMirror();
    anyLive.dispose();
    anySessions.dispose();
    _anyMemory?.dispose();
    _autoSync?.stop();
    pluginRegistry.removeListener(notifyListeners);
    pluginRegistry.dispose();
    _scheduleStore?.removeListener(notifyListeners);
    _scheduleStore?.dispose();
    unawaited(_discovery?.close());
    if (gateway.isAndroid) unawaited(gateway.stopBackgroundService());
    unawaited(_transferManager?.close());
    themeModeNotifier.dispose();
    fontScaleNotifier.dispose();
    uiScaleNotifier.dispose();
    autoZoomOnMaximizeNotifier.dispose();
    fontFamilyNotifier.dispose();
    super.dispose();
  }
}
