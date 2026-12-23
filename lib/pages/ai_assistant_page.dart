import 'dart:async';
import '../services/work_tools.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageFilter;
import 'dart:typed_data' show BytesBuilder;

// ignore: deprecated_member_use
import 'work_markdown.dart';
// ignore: deprecated_member_use
import 'package:flutter/gestures.dart' show PointerScrollEvent;
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:path/path.dart' as p;

import '../models/transfer_models.dart';
import '../reminders/store.dart';
import '../services/any_config.dart';
import '../services/any_remote.dart';
import '../services/any_harness.dart';
import '../services/any_session_store.dart';
import '../services/app_state.dart';
import '../models/any_quick_reply.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/smooth_scroll.dart';
import 'any_settings_page.dart';
import 'streaming_text.dart';

/// Bug 4 三态意图优先滚动状态机：
/// - [followingBottom]: 处于底部，新内容到达时自动跟随；
/// - [userScrolledUp]: 用户主动向上滚/滑（哪怕 1px），立即解绑，严禁自动回吸；
/// - [explicitResume]: 用户显式点击「回到底部」触发的回底动画态；动画期间出现上移立即转 [userScrolledUp]，真正落到最底部（<= 0.5px）才切回 [followingBottom]。
enum _ScrollFollowState { followingBottom, userScrolledUp, explicitResume }

/// 独立「Any」页面（双端统一）：
/// - 左：模式切换胶囊（助理 / 工作）与工作模式历史会话列表；
/// - 中：居中自定义助手名（默认 Any）；
/// - 右：AI 设置图标（多供应商/拉取模型/记忆库）。
/// - 助理模式始终唯一长期会话（无新建入口）；工作模式每次进入默认新建对话 + 招呼语。
class AiAssistantPage extends StatefulWidget {
  const AiAssistantPage({
    required this.appState,
    this.embedded = false,
    this.visible = true,
    this.desktopLayout,
    this.onBack,
    super.key,
  });

  final AppState appState;
  final bool embedded, visible;
  final bool? desktopLayout;
  final VoidCallback? onBack;

  @override
  State<AiAssistantPage> createState() => _AiAssistantPageState();
}

class _AiAssistantPageState extends State<AiAssistantPage>
    with WidgetsBindingObserver {
  int _modeEpoch = 0, _syncEpoch = 0;
  int? _pendingAckEpoch;
  bool _inSettings = false;
  Timer? _modeDebounce;
  Timer? _pulse, _fade;
  bool _running = false,
      _connected = false,
      _synced = false,
      _foreground = true;
  String? _syncTarget;
  void _stopSync() {
    if (_syncTarget != null) widget.appState.stopAnyMirror();
    _syncEpoch++;
    _pulse?.cancel();
    _fade?.cancel();
    if (_running) widget.appState.transferManager.stopWorkSync();
    _running = false;
    _connected = false;
    _synced = false;
    _syncTarget = null;
  }

  void _startSync() {
    _stopSync();
    _bindComputer();
    if (_manualLocalOnly ||
        _inSettings ||
        !Platform.isAndroid ||
        !widget.visible ||
        !_workMode ||
        !_foreground ||
        !_activeSessionId.startsWith('work-')) {
      return;
    }
    final syncEpoch = _syncEpoch;
    final modeEpoch = _modeEpoch;
    bool stale() =>
        !mounted ||
        syncEpoch != _syncEpoch ||
        modeEpoch != _modeEpoch ||
        !_workMode;
    Future<void> tick() async {
      // 流式输出期间暂停非关键后台同步，确保 60fps 动效流畅。
      if (stale() || _running || _busy) return;
      final peers = widget.appState.onlineDevices
          .where((d) => d.device.platform.toLowerCase() == 'windows')
          .toList();
      _syncTarget = _computer;
      bool? result;
      if (_syncTarget != null && peers.any((d) => d.device.id == _syncTarget)) {
        unawaited(
          widget.appState.transferManager.watchWork(
            _syncTarget!,
            _activeSessionId,
            widget.appState.mirrorFrame,
          ),
        );
        _running = true;
        try {
          result = await widget.appState.transferManager.syncWork(
            _syncTarget!,
            _activeSessionId,
          );
          if (stale()) return;
          if (result != null) {
            for (final id in _sessions.pendingWork.keys.where(
              (id) => id != _activeSessionId,
            )) {
              final pushed = await widget.appState.transferManager.syncWork(
                _syncTarget!,
                id,
                uploadOnly: true,
              );
              if (stale()) return;
              if (pushed == true) result = true;
            }
          }
        } finally {
          if (syncEpoch == _syncEpoch) _running = false;
        }
        if (stale()) return;
        // 严禁同步回调反向切换模式或新建工作会话；仅在当前仍是工作模式且本地已有其他会话时就地切换。
        if (!(_busy && _busySessionId == _activeSessionId) &&
            _sessions.sessionById(_activeSessionId) == null) {
          final fallback = _sessions.workSessions.firstOrNull;
          if (fallback != null) {
            setState(() {
              _clearMeter();
              _activeSessionId = fallback.id;
              _overrideModel = null;
              _attachments.clear();
              _resetScrollFollow();
            });
            _restoreDraft();
            _follow();
          }
          return;
        }
      }
      if (stale()) return;
      if (result == true || (!_connected && result != null)) {
        _fade?.cancel();
        setState(() {
          _connected = true;
          _synced = true;
        });
        _fade = Timer(const Duration(milliseconds: 1500), () {
          if (!stale()) setState(() => _synced = false);
        });
      } else if (result == null && _connected) {
        setState(() => _connected = false);
      }
    }

    unawaited(tick());
    _pulse = Timer.periodic(const Duration(seconds: 2), (_) => tick());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _startSync();
  }

  @override
  void didUpdateWidget(AiAssistantPage old) {
    super.didUpdateWidget(old);
    if (old.visible != widget.visible) _startSync();
  }

  final _executing = <String>{};
  final _input = TextEditingController();
  // T51 修复：发完一条消息后输入框原来没有任何回焦逻辑，必须用户自己再点一下才能继续打字。
  late final _inputFocus = FocusNode(onKeyEvent: _handleKey);
  int _selectedSkill = 0;
  final _skillScroll = ScrollController();
  List<String> get _matches {
    final value = _input.text;
    if (!RegExp(r'^/[\w-]*$').hasMatch(value)) return [];
    return _config.skills.keys
        .where((k) => k.contains(value.substring(1).toLowerCase()))
        .toList();
  }

  void _applySkill(String key) {
    final text = '/$key ';
    _input.value = TextEditingValue(
        text: text, selection: TextSelection.collapsed(offset: text.length));
    widget.appState.draftStore.write(_draftKey, text);
    _inputFocus.requestFocus();
    setState(() => _selectedSkill = 0);
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent ||
        _input.value.composing.isValid && !_input.value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final key = e.logicalKey;
    final enter = key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter;
    final choices = _matches;
    if (choices.isNotEmpty && !HardwareKeyboard.instance.isShiftPressed) {
      if (key == LogicalKeyboardKey.arrowDown ||
          key == LogicalKeyboardKey.arrowUp) {
        setState(() => _selectedSkill =
            (_selectedSkill + (key == LogicalKeyboardKey.arrowDown ? 1 : -1)) %
                choices.length);
        if (_skillScroll.hasClients) {
          _skillScroll.jumpTo((_selectedSkill * 40.0)
              .clamp(0.0, _skillScroll.position.maxScrollExtent));
        }
        return KeyEventResult.handled;
      }
      if (enter || key == LogicalKeyboardKey.tab) {
        _applySkill(choices[_selectedSkill % choices.length]);
        return KeyEventResult.handled;
      }
    }
    final kb = HardwareKeyboard.instance;
    if (enter &&
        _desktopLayout &&
        !kb.isShiftPressed &&
        !kb.isControlPressed &&
        !kb.isAltPressed &&
        !kb.isMetaPressed) {
      unawaited(_send());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _shortcutNew() async {
    final needsSession = _workMode || _sessions.workSessions.isNotEmpty;
    if (!_workMode) {
      await _switchMode(true);
      if (!mounted || !_workMode) return;
    }
    if (needsSession) await _newWorkSession();
    if (mounted) _inputFocus.requestFocus();
  }

  void _showTelemetryPopover(
    BuildContext anchor, {
    required String prefix,
    required int used,
    required int limit,
    required int remainPct,
    required int rate,
    required int cachePct,
  }) {
    final box = anchor.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final at = box.localToGlobal(Offset.zero);
    final size = MediaQuery.sizeOf(anchor);
    final left = at.dx.clamp(12.0, (size.width - 232.0).clamp(12.0, size.width));
    final bottom = (size.height - at.dy + 8.0).clamp(12.0, size.height - 140.0);
    showMotionDialog<void>(
      context: context,
      barrierColor: Colors.transparent,
      builder: (ctx) => Stack(
        children: [
          Positioned(
            left: left,
            bottom: bottom,
            child: Material(
              key: const ValueKey('any-telemetry-popover'),
              elevation: 10,
              color: ctx.surface,
              borderRadius: BorderRadius.circular(14),
              child: Container(
                width: 220,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: ctx.line),
                ),
                child: DefaultTextStyle(
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.55,
                    color: ctx.ink,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('$prefix$used / $limit tokens'),
                      Text('剩余上下文：$remainPct%',
                          style: TextStyle(color: ctx.subtle)),
                      Text('输出速率：$rate tok/s'),
                      Text('缓存命中：$cachePct%'),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _telemetry(
    int input, {
    bool showRing = true,
    double gap = 10,
    double ringSize = 15,
  }) =>
      ValueListenableBuilder<int>(
        valueListenable: _paint,
        builder: (context, tick, _) {
          final exact = _reportedTokens != null && _input.text.isEmpty;
          final prefix = exact ? '' : '估算 ';
          final used = (_reportedTokens ?? (input + (_busy ? _outTokens : 0))) +
              estimateTokens(_input.text);
          final ratio = (used / _config.contextLimit).clamp(0.0, 1.0);
          final rate = _writing.elapsedMilliseconds < 100
              ? 0
              : ((_reportedOut ?? _outTokens) *
                      1000 /
                      _writing.elapsedMilliseconds)
                  .round();
          final cachePct =
              (_reportedPrompt != null && _reportedPrompt! > 0)
                  ? (((_reportedCached ?? 0) * 100) / _reportedPrompt!)
                      .round()
                      .clamp(0, 100)
                  : 0;
          final remainPct = ((1 - ratio) * 100).round();
          final ringColor = ratio > .85
              ? const Color(0xffd26962)
              : ratio >= .60
                  ? const Color(0xffc9a96e)
                  : const Color(0xff7aa885);
          final cacheColor =
              cachePct > 0 ? const Color(0xff7aa885) : context.subtle;
          final monoStyle = TextStyle(
            fontSize: 11.5,
            color: context.subtle,
            fontFeatures: const [FontFeature.tabularFigures()],
          );
          return Builder(
            builder: (anchor) => InkWell(
              key: const ValueKey('any-telemetry-trigger'),
              borderRadius: BorderRadius.circular(8),
              onTap: () => _showTelemetryPopover(
                anchor,
                prefix: prefix,
                used: used,
                limit: _config.contextLimit,
                remainPct: remainPct,
                rate: rate,
                cachePct: cachePct,
              ),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('$rate tok/s', style: monoStyle),
                    SizedBox(width: gap),
                    Text(
                      '$cachePct%',
                      style: monoStyle.copyWith(color: cacheColor),
                    ),
                    if (showRing) ...[
                      SizedBox(width: gap),
                      SizedBox.square(
                        dimension: ringSize,
                        child: CircularProgressIndicator(
                          value: ratio,
                          strokeWidth: 2.1,
                          color: ringColor,
                          backgroundColor: context.line,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '${(ratio * 100).round()}%',
                        style: monoStyle.copyWith(color: ringColor),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      );
  Widget _access({bool compact = false}) => PopupMenuButton<String>(
      tooltip: '访问权限',
      enabled: _desktopLayout,
      initialValue: _config.access,
      onSelected: (v) async {
        _config.access = v;
        await _config.updateWorkSettings();
      },
      itemBuilder: (_) => [
            for (final k in ['完全访问', '部分访问', '始终询问'])
              PopupMenuItem(value: k, child: Text(k))
          ],
      child: Container(
          padding: EdgeInsets.symmetric(
              horizontal: compact ? 8 : 10, vertical: compact ? 3 : 4),
          decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: context.line)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(_desktopLayout ? _config.access : '完全访问',
                style: TextStyle(fontSize: 11.5, color: context.ink)),
            if (_desktopLayout) ...[
              const SizedBox(width: 2),
              Icon(Icons.arrow_drop_down_rounded,
                  size: 15, color: context.subtle),
            ],
          ])));

  // T51 修复：聊天消息列表原来没用 SmoothScrollController，鼠标滚轮会一格一格硬跳。
  final _chatScroll = SmoothScrollController();

  // 修复 CI 报错：_workMode 字段声明丢了，但全文件一直在用（_draftKey、_newWorkSession 等）。
  // 助理模式是默认进入的模式，所以默认 false。
  final _drawerKey = GlobalKey<ScaffoldState>();
  bool _workMode = false;
  String _activeSessionId = AnySessionStore.assistantId;
  AnyModelRef? _overrideModel;
  bool _busy = false;
  String? _busySessionId;
  String _streamingText = '';
  final List<AnyAttachment> _attachments = [];

  bool get _desktopLayout =>
      widget.desktopLayout ??
      (Platform.isWindows && !widget.appState.gateway.isAndroid);
  AnyConfigStore get _config => widget.appState.anyConfig;
  AnySessionStore get _sessions => widget.appState.anySessions;
  ReminderStore get _reminderStore =>
      widget.appState.aiReminderStore ?? reminderStore;

  String get _draftKey =>
      _workMode ? 'any:work:$_activeSessionId' : 'any:assistant';

  AnyCancellation? _cancel;
  String? _busyTurnId;
  String? _computer;
  bool _manualLocalOnly = false;
  bool _offline = false;
  void _bindComputer() {
    final app = widget.appState;
    if (!_workMode || _desktopLayout || _manualLocalOnly) {
      _computer = null;
      _offline = false;
      return;
    }
    final peers = app.onlineDevices
        .where(
          (d) =>
              d.device.platform.toLowerCase() == 'windows' &&
              app.deviceStore.byId(d.device.id)?.publicKey ==
                  d.device.publicKey,
        )
        .map((d) => d.device.id);
    final last = app.lastAnyComputer;
    final next = peers.contains(last) ? last : peers.firstOrNull;
    if (next != null) {
      app.lastAnyComputer = next;
      _offline = false;
    } else if (_computer != null) {
      _offline = true;
    }
    _computer = next;
  }

  void _devicesChanged() {
    final before = _computer;
    _bindComputer();
    if (before != _computer && mounted) {
      setState(() {});
      _startSync();
    }
  }

  String? _followedTurn;
  void _mirrorChanged() {
    final live = widget.appState.anyLive.value;
    if (!mounted || !_workMode || live == null || _busy || !widget.visible) {
      return;
    }
    if (_followedTurn != live.turnId) {
      _followedTurn = live.turnId;
      if (_activeSessionId != live.sessionId &&
          _input.text.isEmpty &&
          _attachments.isEmpty &&
          _sessions.sessionById(live.sessionId) != null) {
        setState(() {
          _activeSessionId = live.sessionId;
          _overrideModel = null;
          _clearMeter();
        });
        _restoreDraft();
      }
    }
    if (live.sessionId == _activeSessionId) _follow();
  }

  final _toolEvents = <String>[];
  final _toolHistory = <String, List<String>>{};
  Widget _toolCard(String s) => Card(
      child: ListTile(
          dense: true,
          leading: const Icon(Icons.build_outlined, size: 16),
          title: Text(s)));
  _ScrollFollowState _scrollState = _ScrollFollowState.followingBottom;
  final ValueNotifier<bool> _showJumpBottom = ValueNotifier<bool>(false);
  void _resetScrollFollow() {
    _scrollState = _ScrollFollowState.followingBottom;
    _lastOffset = null;
    if (_showJumpBottom.value) _showJumpBottom.value = false;
  }

  final _paint = ValueNotifier<int>(0);
  final _manualExpandedIds = <String>{};
  bool _thinkingLive = false;
  bool? _activeThoughtManualExpanded;
  final _thinking = Stopwatch(), _writing = Stopwatch();
  int? _reportedTokens, _reportedOut, _reportedPrompt, _reportedCached;
  int _outTokens = 0;
  void _clearMeter() {
    _reportedTokens = null;
    _reportedOut = null;
    _reportedPrompt = null;
    _reportedCached = null;
    _outTokens = 0;
    _writing
      ..stop()
      ..reset();
  }

  void _recordDelta(String delta) {
    if (delta.isEmpty) return;
    _thinking.stop();
    _thinkingLive = false;
    _writing.start();
    _streamingText += delta;
    _outTokens = estimateTokens(_streamingText);
  }

  String _thought = '', _shown = '';
  String _thoughtPrefix = '', _thoughtShown = '';
  final List<StreamingChunk> _liveAnswerChunks = [];
  final List<StreamingChunk> _liveThoughtChunks = [];
  int _chunkSeq = 0;
  int? _frame;
  void _cancelFrame() {
    if (_frame != null) {
      WidgetsBinding.instance.cancelFrameCallbackWithId(_frame!);
    }
    _frame = null;
  }

  void _compactChunks(
    List<StreamingChunk> chunks,
    void Function(String) appendPrefix,
    int nowMs,
  ) {
    while (chunks.isNotEmpty &&
        (nowMs - chunks.first.createdAtMs >= 190 || chunks.length > 16)) {
      appendPrefix(chunks.removeAt(0).text);
    }
  }

  int _nextChunkEnd(String full, int currentLen, int backlog) {
    final step = backlog > 180
        ? 4
        : backlog > 80
            ? 3
            : backlog > 24
                ? 2
                : 1;
    var end = (currentLen + step).clamp(0, full.length);
    if (end < full.length && (full.codeUnitAt(end) & 0xfc00) == 0xdc00) {
      end++;
    }
    return end;
  }

  void _drawNext() {
    if (_frame != null || !mounted) return;
    _frame = WidgetsBinding.instance.scheduleFrameCallback((_) {
      _frame = null;
      if (!mounted || !_busy) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final thoughtRest = _thought.length - _thoughtShown.length;
      if (thoughtRest > 0) {
        final end = _nextChunkEnd(_thought, _thoughtShown.length, thoughtRest);
        final piece = _thought.substring(_thoughtShown.length, end);
        _thoughtShown = _thought.substring(0, end);
        _liveThoughtChunks.add(
          StreamingChunk(id: ++_chunkSeq, text: piece, createdAtMs: nowMs),
        );
      }
      _compactChunks(_liveThoughtChunks, (s) => _thoughtPrefix += s, nowMs);

      final rest = _streamingText.length - _shown.length;
      if (rest > 0) {
        final end = _nextChunkEnd(_streamingText, _shown.length, rest);
        final piece = _streamingText.substring(_shown.length, end);
        _shown = _streamingText.substring(0, end);
        _liveAnswerChunks.add(
          StreamingChunk(id: ++_chunkSeq, text: piece, createdAtMs: nowMs),
        );
      }
      _compactChunks(_liveAnswerChunks, (s) => _shownPrefix += s, nowMs);

      _paint.value++;
      _follow();
      final pendingAnim =
          _liveAnswerChunks.isNotEmpty || _liveThoughtChunks.isNotEmpty;
      if (_shown.length < _streamingText.length ||
          _thoughtShown.length < _thought.length ||
          pendingAnim) {
        _drawNext();
      }
    });
  }

  String _shownPrefix = '';

  String? _mirrorChunkKey;
  String _mirrorPrefix = '';
  final List<StreamingChunk> _mirrorChunks = [];
  bool? _mirrorThoughtExpanded;

  void _syncMirrorKey(String sessionId, String turnId) {
    final key = '$sessionId/$turnId';
    if (_mirrorChunkKey == key) return;
    _mirrorChunkKey = key;
    _mirrorPrefix = '';
    _mirrorChunks.clear();
    _mirrorThoughtExpanded = null;
  }

  Widget _mirrorReasoning(
    String thought,
    bool thinkingActive,
    String sessionId,
    String turnId,
  ) {
    _syncMirrorKey(sessionId, turnId);
    final expanded = _mirrorThoughtExpanded ?? thinkingActive;
    return ThinkingStreamCard(
      key: const ValueKey('mirror-active-thought'),
      title: thinkingActive ? '思考中' : '思考过程',
      leading: _InfinityMark(animated: thinkingActive),
      expanded: expanded,
      active: false,
      textStyle: TextStyle(color: context.subtle, fontSize: 13, height: 1.5),
      staticText: thought,
      onToggle: () {
        setState(() => _mirrorThoughtExpanded = !expanded);
      },
    );
  }

  Widget _mirrorAnswerText(
    String cleanText,
    String sessionId,
    String turnId,
  ) {
    _syncMirrorKey(sessionId, turnId);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _compactChunks(_mirrorChunks, (s) => _mirrorPrefix += s, nowMs);
    final buffer = StringBuffer(_mirrorPrefix);
    for (final chunk in _mirrorChunks) {
      buffer.write(chunk.text);
    }
    final shown = buffer.toString();
    if (cleanText.startsWith(shown)) {
      final next = cleanText.substring(shown.length);
      if (next.isNotEmpty) {
        _mirrorChunks.add(
          StreamingChunk(id: ++_chunkSeq, text: next, createdAtMs: nowMs),
        );
      }
    } else {
      var keep = 0;
      final limit = cleanText.length < shown.length
          ? cleanText.length
          : shown.length;
      while (keep < limit &&
          cleanText.codeUnitAt(keep) == shown.codeUnitAt(keep)) {
        keep++;
      }
      if (keep > 0 &&
          keep < cleanText.length &&
          (cleanText.codeUnitAt(keep) & 0xfc00) == 0xdc00) {
        keep--;
      }
      _mirrorPrefix = cleanText.substring(0, keep);
      _mirrorChunks.clear();
      final rest = cleanText.substring(keep);
      if (rest.isNotEmpty) {
        _mirrorChunks.add(
          StreamingChunk(id: ++_chunkSeq, text: rest, createdAtMs: nowMs),
        );
      }
    }
    if (cleanText.isEmpty) return const SizedBox.shrink();
    return StreamingFadeText(
      prefix: _mirrorPrefix,
      chunks: List.of(_mirrorChunks),
      active: true,
      showCursorDot: true,
      style: const TextStyle(height: 1.5),
    );
  }

  Widget _reasoning(String text, bool active, [String? id, int ms = 0]) {
    final isLive = active && id == null;
    final expanded = isLive
        ? (_activeThoughtManualExpanded ?? _thinkingLive)
        : _manualExpandedIds.contains(id);
    final label = isLive && _thinkingLive
        ? '思考中'
        : '思考过程 · ${(ms / 1000).toStringAsFixed(1)}s';
    return ThinkingStreamCard(
      key: ValueKey(id != null ? 'thought-$id' : 'active-thought'),
      title: label,
      leading: _InfinityMark(animated: isLive && _thinkingLive),
      expanded: expanded,
      active: isLive && _thinkingLive,
      textStyle: TextStyle(color: context.subtle, fontSize: 13, height: 1.5),
      staticText: isLive ? null : text,
      livePrefix: isLive ? _thoughtPrefix : '',
      liveChunks: isLive ? List.of(_liveThoughtChunks) : const [],
      onToggle: () {
        setState(() {
          if (isLive) {
            _activeThoughtManualExpanded = !expanded;
          } else if (id != null) {
            if (_manualExpandedIds.contains(id)) {
              _manualExpandedIds.remove(id);
            } else {
              _manualExpandedIds.add(id);
            }
          }
        });
      },
    );
  }

  AnyHarness get _harness {
    final token = _cancel;
    return AnyHarness(
        cancellation: token,
        desktopTools: Platform.isWindows,
        policy: _config,
        autoExecute: _config.autoExecute,
        directEdits: true,
        completion: widget.appState.anyCompletion ??
            (provider, model, request, {onDelta}) => defaultAnyCompletion(
                provider, model, request,
                onDelta: onDelta, cancellation: token));
  }

  Future<void> _stop() async {
    final targetSession = _busySessionId ?? _activeSessionId;
    final text = _streamingText;
    final thought = _thought;
    final thoughtMs = _thinking.elapsedMilliseconds;
    final tools = List<String>.of(_toolEvents);
    _cancel?.stop();
    _cancel = null;
    _cancelFrame();
    _thinking.stop();
    _writing.stop();
    setState(() {
      _busy = false;
      _busySessionId = null;
      _thinkingLive = false;
      _activeThoughtManualExpanded = null;
      _streamingText = '';
      _shown = '';
      _shownPrefix = '';
      _thought = '';
      _thoughtPrefix = '';
      _thoughtShown = '';
      _liveAnswerChunks.clear();
      _liveThoughtChunks.clear();
    });
    if (text.isNotEmpty || thought.isNotEmpty || tools.isNotEmpty) {
      final stoppedId = 'a-$_busyTurnId';
      if (tools.isNotEmpty) {
        _toolHistory[stoppedId] = tools;
      }
      await _sessions.appendMessage(
          targetSession,
          AnyChatMessage(
              id: stoppedId,
              thought: thought,
              thoughtMs: thoughtMs,
              role: 'assistant',
              content: text.isEmpty ? '已停止' : text,
              timestamp: DateTime.now()));
    }
  }

  Future<void> _rewind(AnyChatMessage m) async {
    if (_busy && _busySessionId == _activeSessionId) return;
    await _sessions.rewind(_activeSessionId, m.id);
    if (!mounted) return;
    _input.text = m.originalText ?? m.content;
    widget.appState.draftStore.write(_draftKey, _input.text);
    setState(() {
      _attachments
        ..clear()
        ..addAll(m.attachments.map((a) => AnyAttachment(
            name: a['name'],
            text: a['text'],
            dataUrl: a['dataUrl'],
            isImage: a['isImage'] == true)));
    });
    _inputFocus.requestFocus();
  }

  void _chooseModel(BuildContext anchor) {
    final desktop = _desktopLayout;
    bool expanded = !desktop;
    Widget panel(BuildContext ctx) => StatefulBuilder(builder: (ctx, refresh) {
          final options = anyReasoningEffortOptions;
          final index = options
              .indexWhere((v) =>
                  v.$1 ==
                  (_config.reasoningEffort == 'auto'
                      ? 'medium'
                      : _config.reasoningEffort))
              .clamp(0, options.length - 1);
          final model = _currentModel();
          void effort(String value) {
            unawaited(_config.setReasoningEffort(value));
            refresh(() {});
          }

          return Material(
              color:
                  desktop ? ctx.surface.withValues(alpha: 0.88) : ctx.surface,
              borderRadius: BorderRadius.circular(22),
              clipBehavior: Clip.antiAlias,
              child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.all(16),
                  children: [
                    Row(children: [
                      const SizedBox(width: 48),
                      Expanded(
                          child: TextButton(
                              onPressed: () =>
                                  refresh(() => expanded = !expanded),
                              child: Column(children: [
                                Text(_config.reasoningEffort == "auto"
                                    ? "跟随模型"
                                    : options[index].$2),
                                Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Flexible(
                                          child: Text(
                                              model == null
                                                  ? '选择模型'
                                                  : _config.modelDisplayName(
                                                      model.$2),
                                              overflow: TextOverflow.ellipsis)),
                                      const Icon(Icons.chevron_right, size: 16)
                                    ])
                              ]))),
                      IconButton(
                          tooltip: '重置',
                          icon: const Icon(Icons.restart_alt),
                          onPressed: () => effort('auto'))
                    ]),
                    EffortTrack(
                        index: index, onChange: (i) => effort(options[i].$1)),
                    if (_config.allModels.isEmpty)
                      ListTile(
                          title: const Text('配置模型供应商'),
                          onTap: () {
                            Navigator.pop(ctx);
                            _openSettings();
                          }),
                    if (expanded)
                      for (final ref in _config.allModels)
                        ListTile(
                            title: Text(_config.fullLabelForRef(ref)),
                            selected: model?.$2 == ref.modelId &&
                                model?.$1.id == ref.providerId,
                            onTap: () {
                              setState(() => _overrideModel = ref);
                              unawaited(_config.setModelSlots(
                                  assistantDefault: ref,
                                  workDefault: ref,
                                  updateAssistant: !_workMode,
                                  updateWork: _workMode));
                              Navigator.pop(ctx);
                            })
                  ]));
        });
    if (!desktop) {
      showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          builder: (c) => SafeArea(
              child: SizedBox(
                  height: MediaQuery.sizeOf(c).height * .5, child: panel(c))));
      return;
    }
    final box = anchor.findRenderObject() as RenderBox;
    final at = box.localToGlobal(Offset.zero);
    final size = MediaQuery.sizeOf(anchor);
    showMotionDialog<void>(
        context: context,
        barrierColor: Colors.transparent,
        builder: (c) => Stack(children: [
              Positioned(
                  right: (size.width - at.dx - 48).clamp(0.0, size.width * .45),
                  bottom: size.height - at.dy + 4,
                  child: Material(
                      elevation: 12,
                      color: Colors.transparent,
                      clipBehavior: Clip.antiAlias,
                      borderRadius: BorderRadius.circular(22),
                      child: ConstrainedBox(
                          constraints: BoxConstraints(
                              maxWidth: 320,
                              maxHeight: (at.dy - 36).clamp(100.0, 480.0)),
                          child: BackdropFilter(
                              filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                              child: panel(c)))))
            ]));
  }

  AnyToolContext get _toolContext => AnyToolContext(
        reminderStore: _reminderStore,
        memoryStore: widget.appState.anyMemory,
        searchConfig: _config.search,
        scheduleStore: widget.appState.maybeScheduleStore,
        chatStore: widget.appState.maybeChatStore,
        sendToPeer: widget.appState.sendTextByPeerQuery,
        listPeers: () =>
            [for (final d in widget.appState.devices) d.device.name],
        workspaceDir: widget.appState.anyWorkspaceDir,
        mcpManager: widget.appState.mcpClient,
        callPhoneRpc: widget.appState.callPhoneRpcByQuery,
      );

  @override
  void initState() {
    super.initState();
    widget.appState.addListener(_devicesChanged);
    widget.appState.anyLive.addListener(_mirrorChanged);
    _config.addListener(_syncModeFromConfig);
    WidgetsBinding.instance.addObserver(this);
    _foreground =
        (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) ==
            AppLifecycleState.resumed;
    _chatScroll.addListener(_trackPosition);
    _restoreDraft();
    if (_config.workMode) {
      final last = _sessions.workSessions.firstOrNull;
      _workMode = true;
      _bindComputer();
      if (last == null) {
        _activeSessionId = 'pending';
        unawaited(_newWorkSession());
      } else {
        _activeSessionId = last.id;
        _startSync();
        _restoreDraft();
        _follow();
      }
    } else {
      _workMode = false;
      _activeSessionId = AnySessionStore.assistantId;
      _follow();
    }
  }

  @override
  void dispose() {
    _modeDebounce?.cancel();
    widget.appState.removeListener(_devicesChanged);
    widget.appState.anyLive.removeListener(_mirrorChanged);
    _config.removeListener(_syncModeFromConfig);
    WidgetsBinding.instance.removeObserver(this);
    _stopSync();
    _cancel?.stop();
    _cancelFrame();
    unawaited(widget.appState.draftStore.flush());
    _input.dispose();
    _skillScroll.dispose();
    _inputFocus.dispose();
    _paint.dispose();
    _showJumpBottom.dispose();
    _chatScroll.removeListener(_trackPosition);
    _chatScroll.dispose();
    super.dispose();
  }

  void _restoreDraft() {
    final text = widget.appState.draftStore.read(_draftKey);
    // 只在文本真正变化时才覆盖，避免光标被重置到最后一行。
    if (_input.text == text) return;
    _input.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  Future<void> _newWorkSession() async {
    final epoch = ++_modeEpoch;
    _pendingAckEpoch = epoch;
    _modeDebounce?.cancel();
    _stopSync();
    unawaited(widget.appState.draftStore.flush());
    final created = await _sessions.createWorkSession();
    if (!mounted || epoch != _modeEpoch) return;
    setState(() {
      _workMode = true;
      _bindComputer();
      _clearMeter();
      _activeSessionId = created.id;
      _attachments.clear();
      _overrideModel = null;
    });
    unawaited(_config.setWorkMode(true, epoch: epoch).then((ackEpoch) {
      if (mounted && ackEpoch == _modeEpoch && _pendingAckEpoch == ackEpoch) {
        _pendingAckEpoch = null;
      }
    }));
    _modeDebounce = Timer(const Duration(milliseconds: 260), () {
      if (mounted && epoch == _modeEpoch && _workMode) _startSync();
    });
    _restoreDraft();
  }

  static const _textExtensions = {
    'txt',
    'md',
    'markdown',
    'csv',
    'tsv',
    'json',
    'yaml',
    'yml',
    'xml',
    'html',
    'htm',
    'log',
    'dart',
    'py',
    'js',
    'ts',
    'java',
    'kt',
    'c',
    'cpp',
    'h',
    'go',
    'rs',
    'sh',
    'bat',
    'ps1',
    'sql',
    'ini',
    'conf',
    'toml',
    'tex',
  };
  static const _imageExtensions = {'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp'};

  Future<List<int>> _readAttachmentBytes(
      TransferItem item, int maxBytes) async {
    if (item.data != null) return item.data!;
    final path = item.path;
    if (path != null) {
      final file = File(path);
      final length = await file.length();
      if (length > maxBytes) throw StateError('文件过大');
      return file.readAsBytes();
    }
    final gateway = widget.appState.gateway;
    final builder = BytesBuilder();
    var offset = 0;
    while (true) {
      final chunk = await gateway.readChunk(item, offset, 32 * 1024);
      if (chunk.isEmpty) break;
      builder.add(chunk);
      offset += chunk.length;
      if (offset > maxBytes) throw StateError('文件过大');
    }
    return builder.takeBytes();
  }

  Future<void> _pickAttachments({required bool images}) async {
    final gateway = widget.appState.gateway;
    final items =
        images ? await gateway.pickImages() : await gateway.pickFiles();
    for (final item in items) {
      try {
        final ext = p.extension(item.name).replaceFirst('.', '').toLowerCase();
        if (_imageExtensions.contains(ext)) {
          final mime = const {
            'jpg': 'image/jpeg',
            'jpeg': 'image/jpeg',
            'png': 'image/png',
            'gif': 'image/gif',
            'webp': 'image/webp',
            'bmp': 'image/bmp',
          }[ext]!;
          final bytes = await _readAttachmentBytes(item, 1200 * 1024);
          final attachment = AnyAttachment(
            name: item.name,
            dataUrl: 'data:$mime;base64,${base64Encode(bytes)}',
            isImage: true,
          );
          if (mounted) setState(() => _attachments.add(attachment));
        } else if (officeTypes.contains(ext)) {
          final bytes = await _readAttachmentBytes(item, 8 * 1024 * 1024);
          final body = documentText(ext, bytes);
          if (body.trim().isEmpty) throw const FormatException('未提取到文档正文');
          if (mounted) {
            setState(() => _attachments.add(AnyAttachment(
                name: item.name,
                text: body.length > 40000
                    ? '${body.substring(0, 40000)}…（已截断）'
                    : body)));
          }
        } else if (_textExtensions.contains(ext) || item.isText) {
          final bytes = await _readAttachmentBytes(item, 512 * 1024);
          var text = utf8.decode(bytes, allowMalformed: true);
          if (text.length > 12000) {
            text = '${text.substring(0, 12000)}\n…（已截断）';
          }
          final attachment = AnyAttachment(name: item.name, text: text);
          if (mounted) setState(() => _attachments.add(attachment));
        } else {
          final bytes = await _readAttachmentBytes(item, 64 * 1024);
          final attachment = AnyAttachment(
            name: item.name,
            text: '（二进制文件，未读取内容，大小约 ${bytes.length} 字节）',
          );
          if (mounted) setState(() => _attachments.add(attachment));
        }
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('添加附件失败（${item.name}）：$error')));
        }
      }
    }
  }

  /// 离开页面再回来时 State 可能被销毁重建，config 里持久化的模式才是
  /// 准绳：config 变化后若与本页 _workMode 分歧、且没有本页发起的待确认
  /// 切换，就以 config 为准调 _switchMode 同步过来（14 状态记忆）。
  void _syncModeFromConfig() {
    if (!mounted || _pendingAckEpoch != null) return;
    if (_config.workMode != _workMode) {
      unawaited(_switchMode(_config.workMode));
    }
  }

  Future<void> _switchMode(bool workMode) async {
    if (_workMode == workMode) return;
    // 第 1 步：本地乐观提交 + 单调递增 modeSwitchEpoch。
    final epoch = ++_modeEpoch;
    _pendingAckEpoch = epoch;
    _modeDebounce?.cancel();
    _stopSync();
    final last = workMode ? _sessions.workSessions.firstOrNull : null;
    setState(() {
      _overrideModel = null;
      _attachments.clear();
      _clearMeter();
      _workMode = workMode;
      _bindComputer();
      _activeSessionId =
          workMode ? last?.id ?? 'pending' : AnySessionStore.assistantId;
      _resetScrollFollow();
    });
    if (workMode && _desktopLayout && !_sessions.expanded) {
      unawaited(_sessions.setExpanded(true));
    }
    unawaited(widget.appState.draftStore.flush());
    // 第 2/3 步：串行持久化，仅同 epoch ACK 才释放保护锁。
    unawaited(_config.setWorkMode(workMode, epoch: epoch).then((ackEpoch) {
      if (mounted && ackEpoch == _modeEpoch && _pendingAckEpoch == ackEpoch) {
        _pendingAckEpoch = null;
      }
    }));
    if (workMode && last == null) {
      final created = await _sessions.createWorkSession();
      if (!mounted || epoch != _modeEpoch || !_workMode) return;
      setState(() => _activeSessionId = created.id);
    }
    // >=250ms 防抖闸门后才允许开启工作模式同步；助手模式保持彻底断流。
    if (workMode) {
      _modeDebounce = Timer(const Duration(milliseconds: 260), () {
        if (mounted && epoch == _modeEpoch && _workMode) _startSync();
      });
    }
    _restoreDraft();
    _follow();
  }

  void _openWorkSessions() {
    if (_desktopLayout) {
      unawaited(_sessions.setExpanded(!_sessions.expanded));
    } else {
      _drawerKey.currentState?.openDrawer();
    }
  }

  Future<void> _selectWork(String? id) async {
    _drawerKey.currentState?.closeDrawer();
    if (id == null) {
      await _newWorkSession();
      return;
    }
    final epoch = ++_modeEpoch;
    await widget.appState.draftStore.flush();
    if (!mounted || epoch != _modeEpoch || _sessions.sessionById(id) == null) {
      return;
    }
    setState(() {
      _clearMeter();
      _activeSessionId = id;
      _startSync();
      _overrideModel = null;
      _attachments.clear();
      _resetScrollFollow();
    });
    _restoreDraft();
    _follow();
  }

  Future<void> _deleteWork(AnySession item) async {
    final list = _sessions.workSessions;
    final index = list.indexWhere((e) => e.id == item.id);
    if (index < 0) return;
    final ok = await showMotionDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: const Text('删除对话？'),
                content: Text(item.title),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('取消')),
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('删除')),
                ]));
    if (!mounted || ok != true) return;
    if (_busy && _busySessionId == item.id) {
      await _stop();
    }
    final active = item.id == _activeSessionId;
    await _sessions.deleteSession(item.id);
    if (!mounted) return;
    widget.appState.draftStore.clear('any:work:${item.id}');
    if (active) {
      final left = _sessions.workSessions;
      await _selectWork(
          left.isEmpty ? null : left[index.clamp(0, left.length - 1)].id);
    }
  }

  Future<void> _openSettings() async {
    _inSettings = true;
    _stopSync();
    await Navigator.of(context).push(
      motionPageRoute<void>(
        context,
        builder: (_) => AnySettingsPage(
          configStore: _config,
          memoryStore: widget.appState.anyMemory,
          mcpManager: widget.appState.mcpClient,
        ),
      ),
    );
    if (mounted) {
      _inSettings = false;
      _startSync();
    }
  }

  (AnyProvider, String)? _currentModel() {
    final ref = _overrideModel;
    if (ref != null) {
      final p = _config.providerById(ref.providerId);
      if (p != null && p.enabled && p.validUrl && p.hasCredential) {
        return (p, ref.modelId);
      }
    }
    return _config.resolveModel(workMode: _workMode);
  }

  /// T50 修复：选中一段回复文字后点"引用"，把它放进输入框（参照 opencode 的做法），
  /// 光标停在最前面方便接着写自己的话，然后回车发送。
  void _quoteSelection(String quoted) {
    final trimmed = quoted.trim();
    if (trimmed.isEmpty) return;
    final quoteBlock =
        '${trimmed.split('\n').map((l) => '> $l').join('\n')}\n\n';
    final next = quoteBlock + _input.text;
    _input.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: quoteBlock.length),
    );
    _inputFocus.requestFocus();
  }

  Future<void> _send({String? quickValue}) async {
    final text = quickValue ?? _input.text.trim();
    if (_activeSessionId == 'pending' ||
        _busy ||
        (text.isEmpty && _attachments.isEmpty)) {
      return;
    }
    final resolved = _currentModel();
    final sessionId = _workMode
        ? _activeSessionId
        : AnySessionStore.assistantId;
    final now = DateTime.now();
    final attachments = quickValue == null
        ? List<AnyAttachment>.of(_attachments)
        : <AnyAttachment>[];

    if (quickValue == null) _input.clear();
    // T51 修复：清空输入框后立刻把焦点带回去，不用再手动点一下才能继续打字。
    _inputFocus.requestFocus();
    _bindComputer();
    final app = widget.appState;
    final target = _computer;
    final turnId = _busyTurnId = now.microsecondsSinceEpoch.toString();
    final envelope = AnyDeviceEnvelope(
      sourceDevice: _desktopLayout ? 'windows_pc' : 'android',
      deviceName: app.anyDeviceName,
      pcBridgeOnline: target != null,
      bridgeTargetName: app.deviceStore.byId(target ?? '')?.name,
    );
    final token = _cancel = AnyCancellation()..envelope = envelope;
    AnyStreamLedger? local;
    void publish(String kind, String value) {
      if (local?.finished == false) local!.record(kind, value);
    }

    token.onUsageDetail =
        ({
          required int totalTokens,
          required int completionTokens,
          int? promptTokens,
          int? cachedTokens,
        }) {
          if (!mounted || token.stopped) return;
          _reportedTokens = totalTokens;
          _reportedOut = completionTokens;
          if (promptTokens != null) _reportedPrompt = promptTokens;
          if (cachedTokens != null) _reportedCached = cachedTokens;
          _paint.value++;
        };
    token.onThought = (s) {
      if (!mounted || token.stopped || s.isEmpty) return;
      publish('thinking_delta', s);
      _thinking.start();
      _thinkingLive = true;
      _thought = readableThought(_thought + s);
      _drawNext();
    };
    _resetScrollFollow();
    setState(() {
      _toolEvents.clear();
      if (quickValue == null) _attachments.clear();
      _busy = true;
      _busySessionId = sessionId;
      _thinkingLive = false;
      _activeThoughtManualExpanded = null;
      _thinking
        ..stop()
        ..reset();
      _writing
        ..stop()
        ..reset();
      _clearMeter();
      _shown = _streamingText = _thought = '';
      _shownPrefix = _thoughtPrefix = _thoughtShown = '';
      _liveAnswerChunks.clear();
      _liveThoughtChunks.clear();
    });
    _follow();
    if (quickValue == null) widget.appState.draftStore.clear(_draftKey);
    final displayText = attachments.isEmpty
        ? text
        : '$text${text.isEmpty ? '' : '\n'}${attachments.map((a) => '[附件] ${a.name}').join('\n')}';
    try {
      await _sessions.appendMessage(
        sessionId,
        AnyChatMessage(
          originalText: text,
          attachments: [
            for (final a in attachments)
              {
                'name': a.name,
                'text': a.text,
                'isImage': a.isImage,
                'dataUrl': a.dataUrl,
              },
          ],
          id: 'u-${now.microsecondsSinceEpoch}',
          role: 'user',
          content: displayText,
          timestamp: now,
        ),
      );

      if (!mounted || token.stopped) return;
      _follow();
      final ledger = AnyStreamLedger(
        sessionId: sessionId,
        turnId: turnId,
        envelope: envelope,
        userText: displayText,
      );
      if (sessionId.startsWith("work-") && _desktopLayout && resolved != null) {
        local = ledger;
        app.publishWork(ledger);
      }
      token.onToolResult = (s) {
        if (!mounted || token.stopped) return;
        publish('tool_result', s);
        _toolEvents.add(s);
        _drawNext();
      };
      var tail = '';
      var inOptions = false;
      void delta(String s) {
        if (!mounted || token.stopped || inOptions) return;
        // Keep a possible split protocol opener out of both live streams.
        s = tail + s;
        tail = '';
        final lower = s.toLowerCase();
        for (final marker in const ['<quick_replies>', '```quick_replies']) {
          final index = lower.indexOf(marker);
          if (index >= 0) {
            s = s.substring(0, index);
            inOptions = true;
            break;
          }
          for (var n = marker.length - 1; n > tail.length; n--) {
            if (lower.endsWith(marker.substring(0, n))) {
              tail = s.substring(s.length - n);
              break;
            }
          }
        }
        if (!inOptions) s = s.substring(0, s.length - tail.length);
        if (s.isEmpty) return;
        publish('text_delta', s);
        _recordDelta(s);
        _drawNext();
      }

      void tool(String s) {
        if (!mounted || token.stopped) return;
        publish('tool_call', s);
        _toolEvents.add(s);
        _drawNext();
      }

      final work = sessionId.startsWith('work-') && app.anyCompletion == null;
      if (_workMode && attachments.any((a) => a.isImage)) {
        tool('已附加图片（支持多模态视觉 / OCR 解析）');
      }
      final task = [
        _config.expandSkill(text),
        for (final a in attachments)
          if (a.text != null) '附件 · ${a.name}\n${a.text}',
      ].join('\n');
      final historyBefore =
          _sessions
              .sessionById(sessionId)
              ?.messages
              .reversed
              .skip(1)
              .take(10)
              .toList()
              .reversed ??
          [];
      final prompt = [
        quickReplyProtocol,
        for (final m in historyBefore)
          '${m.role}: ${m.role == 'assistant' ? parseQuickReplies(m.content).cleanText : m.content}',
        task,
      ].join('\n');
      String? answer;
      if (work && target != null && !_desktopLayout) {
        if (task.length > 64000) throw const FormatException('远程任务过长，请缩短文本或附件');
        final channel = await app.transferManager
            .openAnyChannel(target)
            .catchError((_) => null);
        if (channel == null) {
          _stopSync();
          tool('电脑已离线，切换为手机端能力');
          token.envelope = AnyDeviceEnvelope(
            sourceDevice: 'android',
            deviceName: app.anyDeviceName,
            pcBridgeOnline: false,
          );
          if (mounted) {
            setState(() {
              _computer = null;
              _offline = true;
            });
          }
        } else {
          answer = await sendAnyTask(
            channel,
            task,
            _config.reasoningEffort,
            token,
            delta,
            tool,
            (s) => app.confirmAny('允许电脑执行？', s),
            ledger: ledger,
            reconnect: () => app.transferManager
                .openAnyChannel(target)
                .catchError((_) => null),
          );
        }
      }
      if (resolved == null && answer == null) {
        await _sessions.appendMessage(
          sessionId,
          AnyChatMessage(
            id: 'a-${DateTime.now().microsecondsSinceEpoch}',
            role: 'assistant',
            content: '尚未配置可用模型，请点击右上角图标添加供应商与模型。',
            timestamp: DateTime.now(),
          ),
        );
        return;
      }

      final session = _sessions.sessionById(sessionId);
      final history = session?.messages ?? const [];
      final prior = history.isEmpty
          ? const <AnyChatMessage>[]
          : history.sublist(0, history.length - 1);
      if (work && _desktopLayout && resolved != null) {
        answer = await app.goose.run(
          provider: resolved.$1,
          model: resolved.$2,
          effort: _config.reasoningEffort,
          prompt: prompt,
          context: _toolContext,
          token: token,
          ask: (s) => app.confirmAny('允许电脑操作？', s),
          config: _config,
          auto: _config.autoExecute,
          delta: delta,
          tool: tool,
        );
      }
      final result = answer != null
          ? AnyTurnResult(content: answer)
          : await _harness.runTurn(
              provider: resolved!.$1,
              modelId: resolved.$2,
              assistantName: _config.assistantName,
              workMode: _workMode,
              history: prior,
              userText: _config.expandSkill(text),
              ctx: _toolContext,
              reasoningEffort: _config.reasoningEffort,
              attachments: attachments,
              onDelta: delta,
            );
      if (token.stopped || !mounted) return;
      final parsed = parseQuickReplies(result.content);
      final block = result.quickReplies ?? parsed.block;
      publish('done', parsed.cleanText);
      final id = 'a-$turnId';
      _writing.stop();
      _thinking.stop();
      if (_toolEvents.isNotEmpty) _toolHistory[id] = List.of(_toolEvents);
      await _sessions.appendMessage(
        sessionId,
        AnyChatMessage(
          id: id,
          role: 'assistant',
          content: parsed.cleanText,
          attachments: [if (block != null) {'quick_replies':block.toJson()}],
          thought: _thought,
          thoughtMs: _thinking.elapsedMilliseconds,
          timestamp: DateTime.now(),
          evidence: result.evidence,
          pendingActions: result.pendingActions,
        ),
      );
    } catch (e) {
      if (token.stopped) return;
      _writing.stop();
      _thinking.stop();
      publish('error', '请求失败：$e');
      final errId = 'a-$turnId';
      if (_toolEvents.isNotEmpty) _toolHistory[errId] = List.of(_toolEvents);
      final partial = _streamingText.trim();
      await _sessions.appendMessage(
        sessionId,
        AnyChatMessage(
          id: errId,
          role: 'assistant',
          thought: _thought,
          thoughtMs: _thinking.elapsedMilliseconds,
          content: partial.isEmpty ? '请求失败：$e' : '$partial\n\n请求中断：$e',
          timestamp: DateTime.now(),
        ),
      );
    } finally {
      publish('error', '已停止');
      if (mounted && _cancel == token) {
        _cancelFrame();
        _cancel = null;
        _follow();
        setState(() {
          _writing.stop();
          _thinking.stop();
          _busy = false;
          _busySessionId = null;
          _thinkingLive = false;
          _activeThoughtManualExpanded = null;
          _streamingText = '';
          _shown = '';
          _shownPrefix = '';
          _thought = '';
          _thoughtPrefix = '';
          _thoughtShown = '';
          _liveAnswerChunks.clear();
          _liveThoughtChunks.clear();
        });
      }
    }
  }

  Future<void> _confirmAction(
    String sessionId,
    String messageId,
    AnyPendingAction action,
    bool execute,
  ) async {
    if (!execute) {
      await _sessions.updateActionState(
        sessionId,
        messageId,
        action.id,
        status: 'cancelled',
        resultText: '已取消',
      );
      return;
    }
    try {
      if (!_executing.add(action.id)) return;
      final result = await _harness.executePendingAction(action, _toolContext);
      await _sessions.updateActionState(
        sessionId,
        messageId,
        action.id,
        status: 'done',
        resultText: result,
      );
    } catch (e) {
      await _sessions.updateActionState(
        sessionId,
        messageId,
        action.id,
        status: 'failed',
        resultText: '$e',
      );
    }
  }

  double? _lastOffset;
  void _trackPosition() {
    if (!_chatScroll.hasClients) return;
    final p = _chatScroll.position;
    final previous = _lastOffset;
    _lastOffset = p.pixels;
    // reverse: true 模式下 pixels == 0 处于最底部，增大表示向上翻看历史。
    if (_scrollState == _ScrollFollowState.explicitResume) {
      // 「回到底部」动画期间只要出现上移（哪怕 1px）就立刻让位给用户，
      // 不把动画跑完硬切回跟随；真正落到最底部（<= 0.5px）才恢复跟随。
      if (previous != null && p.pixels > previous + 0.5) {
        _scrollState = _ScrollFollowState.userScrolledUp;
      } else if (p.pixels <= 0.5) {
        _scrollState = _ScrollFollowState.followingBottom;
        _showJumpBottom.value = false;
      }
    } else if (p.pixels > (previous ?? 0.0) + 0.5) {
      // 任意 > 0.5px 的上滑立即脱离贴底锁定，绝不暴力回吸。
      _scrollState = _ScrollFollowState.userScrolledUp;
    } else if (_scrollState == _ScrollFollowState.userScrolledUp &&
        previous != null &&
        p.pixels < previous &&
        p.pixels <= 0.5) {
      // 恢复跟随必须回最底部：离底超过 0.5px 一律不算回底。
      _scrollState = _ScrollFollowState.followingBottom;
    }
    final shouldShow =
        _scrollState == _ScrollFollowState.userScrolledUp && p.pixels > 16.0;
    if (_showJumpBottom.value != shouldShow) {
      _showJumpBottom.value = shouldShow;
    }
  }

  Future<void> _jumpToBottom() async {
    if (!_chatScroll.hasClients) return;
    _scrollState = _ScrollFollowState.explicitResume;
    _showJumpBottom.value = false;
    await _chatScroll.animateTo(
      0,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
    if (mounted) {
      // 动画结束时只有真在最底部（<= 0.5px）才算跟随；被用户中途上滑
      // 打断时停在 userScrolledUp，不许动画一完就硬切回跟随。
      _scrollState = _chatScroll.hasClients &&
              _chatScroll.position.pixels <= 0.5
          ? _ScrollFollowState.followingBottom
          : _ScrollFollowState.userScrolledUp;
      _lastOffset = _chatScroll.hasClients ? _chatScroll.position.pixels : 0;
    }
  }

  bool _queuedFollow = false;
  void _follow() {
    if (_scrollState != _ScrollFollowState.followingBottom || _queuedFollow) {
      return;
    }
    _queuedFollow = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queuedFollow = false;
      if (!mounted ||
          !_chatScroll.hasClients ||
          _scrollState != _ScrollFollowState.followingBottom) {
        return;
      }
      final p = _chatScroll.position;
      if (p.pixels > .5) {
        p.jumpTo(0);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_config, _sessions,widget.appState.anyLive]),
      builder: (context, _) {
        final name = _config.assistantName;
        final sessionId =
            _workMode ? _activeSessionId : AnySessionStore.assistantId;
        final live=widget.appState.anyLive.value;
        final messages = _sessions.sessionById(sessionId)?.messages ??
            const <AnyChatMessage>[];

        final resolved = _currentModel();

        final replies = {
          for (final m in messages)
            if (m.role == 'assistant') m.id: parseQuickReplies(m.content),
        };

        // 标题用 Stack 叠在整行之上，左右按钮宽度不对称时也真正居中。
        final header = Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 4),
          child: SizedBox(
            height: 44,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (MediaQuery.sizeOf(context).width > 560)
                  IgnorePointer(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: context.titleFont,
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: context.ink,
                      ),
                    ),
                  ),
                Row(
                  children: [
                    AnimatedSwitcher(
                      duration: motionDurationOf(context),
                      switchInCurve: Curves.linear,
                      switchOutCurve: Curves.linear,
                      layoutBuilder: motionSwitcherLayoutBuilder,
                      transitionBuilder: motionSwitcherTransition,
                      child: _workMode
                          ? Row(
                              key: const ValueKey('mode-work-actions'),
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (!_desktopLayout)
                                  PopupMenuButton<String>(
                                      tooltip: '执行设备',
                                      icon: Icon(_computer == null
                                          ? Icons.smartphone
                                          : Icons.desktop_windows_outlined),
                                      onSelected: (s) => setState(() {
                                            _manualLocalOnly = s.isEmpty;
                                            _offline = false;
                                            if (s.isNotEmpty) {
                                              widget.appState.lastAnyComputer = s;
                                            }
                                            _computer = s.isEmpty ? null : s;
                                            _startSync();
                                          }),
                                      itemBuilder: (_) => [
                                            CheckedPopupMenuItem(
                                                value: '',
                                                checked: _computer == null,
                                                child: const Text('本机对话')),
                                            for (final d
                                                in widget.appState.onlineDevices)
                                              if (d.device.platform
                                                      .toLowerCase() ==
                                                  'windows')
                                                CheckedPopupMenuItem(
                                                    value: d.device.id,
                                                    checked:
                                                        _computer == d.device.id,
                                                    child: Text(d.device.name))
                                          ]),
                                IconButton(
                                  tooltip: '工作对话列表',
                                  onPressed: _openWorkSessions,
                                  icon: const _WorkListIcon(),
                                ),
                                IconButton(
                                  tooltip: '新建对话',
                                  onPressed: _newWorkSession,
                                  icon: Icon(Icons.add_comment_outlined,
                                      color: context.ink),
                                ),
                              ],
                            )
                          : const SizedBox.shrink(
                              key: ValueKey('mode-assistant-actions')),
                    ),
                    const Spacer(),
                    Tooltip(
                      message: _workMode ? '切到助手模式' : '切到工作模式',
                      child: MotionPressable(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: () => unawaited(_switchMode(!_workMode)),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 13, vertical: 7),
                            decoration: BoxDecoration(
                              color: context.surface,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: context.line),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                AnimatedSwitcher(
                                  duration: motionDurationOf(context),
                                  switchInCurve: Curves.linear,
                                  switchOutCurve: Curves.linear,
                                  layoutBuilder: motionSwitcherLayoutBuilder,
                                  transitionBuilder: motionSwitcherTransition,
                                  child: Text(
                                    _workMode ? '工作模式' : '助手模式',
                                    key: ValueKey(
                                        _workMode ? 'mode-work' : 'mode-assistant'),
                                    style: TextStyle(
                                      fontSize: 14.0,
                                      fontWeight: FontWeight.w600,
                                      color: context.ink,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '$name 设置',
                      onPressed: _openSettings,
                      icon: Icon(Icons.hub_outlined, color: context.ink),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );

        final body = SafeArea(
          top: !widget.embedded,
          bottom: !widget.embedded,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 780),
              child: Column(
                children: [
                  header,
                  if (_workMode &&
                      !_desktopLayout &&
                      (_computer != null || _offline))
                    Text(
                      _computer != null ? 'PC 已桥接' : '电脑已离线，切换为手机端能力',
                      style: TextStyle(color: context.subtle, fontSize: 11),
                    )
                  else if (_workMode && Platform.isAndroid && !_manualLocalOnly)
                    AnimatedSize(
                      duration: const Duration(milliseconds: 180),
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 220),
                        opacity: _synced || !_connected ? 1 : 0,
                        child: Text(
                          !_connected ? '电脑未连接，当前展示本地缓存' : '工作对话已同步',
                          style: TextStyle(color: context.subtle, fontSize: 11),
                        ),
                      ),
                    ),
                  Divider(height: 1, color: context.line),
                  Expanded(
                    child: messages.isEmpty && !_busy
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _InfinityMark(large: _desktopLayout),
                                  const SizedBox(height: 12),
                                  Text(
                                    _workMode
                                        ? anyWorkGreeting(DateTime.now())
                                        : '你好，我是$name',
                                    style: TextStyle(
                                      fontSize: _desktopLayout ? 28 : 16,
                                      fontFamily: context.titleFont,
                                      fontWeight: FontWeight.w600,
                                      color: context.ink,
                                    ),
                                  ),
                                  if (resolved == null) ...[
                                    const SizedBox(height: 10),
                                    TextButton(
                                      onPressed: _openSettings,
                                      child: const Text('去配置模型'),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          )
                        : Stack(
                            children: [
                              Listener(
                                onPointerSignal: (event) {
                                  if (event is PointerScrollEvent &&
                                      event.scrollDelta.dy < 0) {
                                    _scrollState =
                                        _ScrollFollowState.userScrolledUp;
                                    if (_chatScroll.hasClients &&
                                        _chatScroll.position.pixels > 16.0) {
                                      _showJumpBottom.value = true;
                                    }
                                  }
                                },
                                child: NotificationListener<
                                    ScrollMetricsNotification>(
                                  onNotification: (n) {
                                    if (n.depth == 0) _follow();
                                    return false;
                                  },
                                  child: NotificationListener<
                                      UserScrollNotification>(
                                    onNotification: (n) {
                                      if (n.depth == 0 &&
                                          n.direction ==
                                              ScrollDirection.reverse) {
                                        _scrollState =
                                            _ScrollFollowState.userScrolledUp;
                                        if (n.metrics.pixels > 16.0) {
                                          _showJumpBottom.value = true;
                                        }
                                      }
                                      return false;
                                    },
                                    child: ListView(
                                      key: ValueKey(sessionId),
                                      reverse: true,
                                      controller: _chatScroll,
                                      padding: const EdgeInsets.fromLTRB(
                                          16, 12, 16, 12),
                                      children: [
                                        if (live != null &&
                                            live.sessionId == sessionId &&
                                            !messages.any(
                                              (m) => m.id == 'a-${live.turnId}',
                                            )) ...[
                                          for (final event in live.tools)
                                            _toolCard(event),
                                          if (live.thought.isNotEmpty)
                                            _mirrorReasoning(
                                              readableThought(
                                                live.thought.toString(),
                                              ),
                                              live.answer.isEmpty,
                                              sessionId,
                                              live.turnId,
                                            ),
                                          if (live.answer.isNotEmpty)
                                            _mirrorAnswerText(
                                              parseQuickReplies(
                                                live.answer.toString(),
                                              ).cleanText,
                                              sessionId,
                                              live.turnId,
                                            ),
                                        ],
                                        if (_busy &&
                                            _busySessionId == sessionId)
                                          ValueListenableBuilder<int>(
                                              valueListenable: _paint,
                                              builder: (context, _, child) =>
                                                  Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                        for (final event
                                                            in _toolEvents)
                                                          _toolCard(event),
                                                        if (_thought.isNotEmpty)
                                                          _reasoning(
                                                              _thought,
                                                              true,
                                                              null,
                                                              _thinking
                                                                  .elapsedMilliseconds)
                                                        else if (_shown.isEmpty)
                                                          const Row(children: [
                                                            _InfinityMark(
                                                                animated: true),
                                                            SizedBox(width: 8),
                                                            Text('思考中')
                                                          ]),
                                                        if (_shown.isNotEmpty)
                                                          StreamingFadeText(
                                                            prefix:
                                                                _shownPrefix,
                                                            chunks: List.of(
                                                                _liveAnswerChunks),
                                                            active: true,
                                                            showCursorDot: true,
                                                            style:
                                                                const TextStyle(
                                                              height: 1.5,
                                                            ),
                                                          ),
                                                      ])),
                                        for (final m in messages.reversed)
                                          Column(
                                            key: ValueKey('msg-${m.id}'),
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              for (final event
                                                  in _toolHistory[m.id] ??
                                                      const <String>[])
                                                _toolCard(event),
                                              if (m.thought.isNotEmpty)
                                                _reasoning(
                                                    readableThought(m.thought),
                                                    false,
                                                    m.id,
                                                    m.thoughtMs),
                                              _MessageBubble(
                                                key: ValueKey(m.id),
                                                onAction: m.role == 'user'
                                                    ? null
                                                    : () async {
                                                        await widget
                                                            .appState.chatStore
                                                            .favoriteReply(m.id,
                                                                replies[m.id]?.cleanText ?? m.content);
                                                        if (context.mounted) {
                                                          ScaffoldMessenger.of(
                                                                  context)
                                                              .showSnackBar(
                                                                  const SnackBar(
                                                                      content: Text(
                                                                          '已加入收藏夹')));
                                                        }
                                                      },
                                                mine: m.role == 'user',
                                                content: replies[m.id]?.cleanText ?? m.content,
                                                pendingActions:
                                                    m.pendingActions,
                                                onQuote: _quoteSelection,
                                                onConfirmAction:
                                                    (action, execute) =>
                                                        unawaited(
                                                            _confirmAction(
                                                                sessionId,
                                                                m.id,
                                                                action,
                                                                execute)),
                                              ),
                                              if (m.role == 'assistant')
                                                if ((replies[m.id]?.block ?? AnyQuickReplyBlock.fromJson(
                                                    m.attachments.firstOrNull?['quick_replies'])) case final block?)
                                                  _QuickReplies(
                                                    block: block,
                                                    enabled: !_busy && m == messages.last,
                                                    focus: _inputFocus.requestFocus,
                                                    send: (value) {
                                                      if (_sessions.sessionById(sessionId)?.messages.lastOrNull == m) {
                                                        unawaited(_send(quickValue:value));
                                                      }
                                                    },
                                                  ),
                                            ],
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              Positioned(
                                bottom: 10,
                                left: 0,
                                right: 0,
                                child: ValueListenableBuilder<bool>(
                                  valueListenable: _showJumpBottom,
                                  builder: (context, visible, _) => visible
                                      ? Center(
                                          child: Material(
                                            key: const ValueKey(
                                                'any-jump-bottom'),
                                            color: context.surface,
                                            elevation: 4,
                                            borderRadius:
                                                BorderRadius.circular(999),
                                            child: InkWell(
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              onTap: () =>
                                                  unawaited(_jumpToBottom()),
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 14,
                                                        vertical: 7),
                                                decoration: BoxDecoration(
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                          999),
                                                  border: Border.all(
                                                      color: context.line),
                                                ),
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Text(
                                                      '回到底部',
                                                      style: TextStyle(
                                                        fontSize: 12,
                                                        color: context.ink,
                                                      ),
                                                    ),
                                                    const SizedBox(width: 4),
                                                    Icon(
                                                      Icons
                                                          .arrow_downward_rounded,
                                                      size: 14,
                                                      color: context.ink,
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                        )
                                      : const SizedBox.shrink(),
                                ),
                              ),
                            ],
                          ),
                  ),
                  Builder(builder: (context) {
                    final recentTokens = messages.reversed.take(10).fold<int>(
                        0, (n, m) => n + estimateTokens(m.content));
                    AnyChatMessage? lastUser;
                    for (final m in messages.reversed) {
                      if (m.role == 'user') {
                        lastUser = m;
                        break;
                      }
                    }
                    final rewindEnabled =
                        !(_busy && _busySessionId == sessionId) &&
                            lastUser != null;
                    Widget buildRewindBtn({bool compact = false}) => Tooltip(
                          message: '回退',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: rewindEnabled
                                ? () => unawaited(_rewind(lastUser!))
                                : null,
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                  horizontal: compact ? 4 : 8, vertical: 4),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.undo_rounded,
                                    size: compact ? 13.5 : 15,
                                    color: rewindEnabled
                                        ? context.subtle
                                        : context.line,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    '回退',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: rewindEnabled
                                          ? context.subtle
                                          : context.line,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );

                    final attachmentsChip = _attachments.isEmpty
                        ? null
                        : Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                for (var i = 0; i < _attachments.length; i++)
                                  InputChip(
                                    avatar: Icon(
                                      _attachments[i].isImage
                                          ? Icons.image_outlined
                                          : Icons.attach_file_rounded,
                                      size: 15,
                                    ),
                                    label: Text(
                                      _attachments[i].name,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    onDeleted: () => setState(
                                        () => _attachments.removeAt(i)),
                                  ),
                              ],
                            ),
                          );
                    final skillMenu = _matches.isEmpty
                        ? null
                        : SizedBox(
                            height:
                                (_matches.length * 40.0).clamp(40.0, 160.0),
                            child: ListView.builder(
                              controller: _skillScroll,
                              itemCount: _matches.length,
                              itemExtent: 40,
                              itemBuilder: (context, i) {
                                final key = _matches[i];
                                return InkWell(
                                  onTap: () => _applySkill(key),
                                  child: Container(
                                    alignment: Alignment.centerLeft,
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12),
                                    color: i == _selectedSkill
                                        ? context.chip
                                        : null,
                                    child: Text('/$key'),
                                  ),
                                );
                              },
                            ),
                          );

                    // ───── Android 手机端：工作模式保留 4 项无边框遥测条，助手模式彻底移除 ─────
                    if (!_desktopLayout) {
                      final mobileModelPill = Builder(
                        builder: (anchor) => InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: () => _chooseModel(anchor),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 11, vertical: 6),
                            decoration: BoxDecoration(
                              color: context.chip,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: context.line),
                            ),
                            child: Text(
                              '${resolved == null ? "选择模型" : _config.modelDisplayName(resolved.$2)} · ${_config.reasoningLabel}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: context.ink,
                              ),
                            ),
                          ),
                        ),
                      );
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_workMode)
                            Padding(
                              key: const ValueKey('any-mobile-tele-strip'),
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                              child: Row(
                                children: [
                                  Flexible(
                                    fit: FlexFit.loose,
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerLeft,
                                      child: _telemetry(
                                        recentTokens,
                                        gap: 14,
                                        ringSize: 13,
                                      ),
                                    ),
                                  ),
                                  const Spacer(),
                                  buildRewindBtn(compact: true),
                                ],
                              ),
                            ),
                          Container(
                            key: const ValueKey('any-input-box'),
                            margin: const EdgeInsets.fromLTRB(12, 2, 12, 8),
                            padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
                            decoration: BoxDecoration(
                              color: Color.alphaBlend(
                                context.ink.withValues(alpha: 0.04),
                                context.surface,
                              ),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(color: context.line),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (attachmentsChip != null) attachmentsChip,
                                if (skillMenu != null) skillMenu,
                                TextField(
                                  controller: _input,
                                  focusNode: _inputFocus,
                                  minLines: 1,
                                  maxLines: 4,
                                  style: const TextStyle(fontSize: 14),
                                  onChanged: (v) {
                                    widget.appState.draftStore
                                        .write(_draftKey, v);
                                    setState(() => _selectedSkill = 0);
                                  },
                                  onSubmitted: (_) => _send(),
                                  textInputAction: TextInputAction.send,
                                  decoration: InputDecoration(
                                    hintText: '与 $name 对话',
                                    filled: false,
                                    isDense: true,
                                    contentPadding: const EdgeInsets.symmetric(
                                        horizontal: 2, vertical: 6),
                                    border: InputBorder.none,
                                    enabledBorder: InputBorder.none,
                                    focusedBorder: InputBorder.none,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Row(
                                  children: [
                                    IconButton(
                                      tooltip: '添加文件',
                                      constraints: const BoxConstraints.tightFor(
                                          width: 32, height: 32),
                                      padding: EdgeInsets.zero,
                                      visualDensity: VisualDensity.compact,
                                      onPressed: () => unawaited(
                                          _pickAttachments(images: false)),
                                      icon: Icon(Icons.add_rounded,
                                          size: 19, color: context.subtle),
                                    ),
                                    const SizedBox(width: 4),
                                    IconButton(
                                      tooltip: '添加图片',
                                      constraints: const BoxConstraints.tightFor(
                                          width: 32, height: 32),
                                      padding: EdgeInsets.zero,
                                      visualDensity: VisualDensity.compact,
                                      onPressed: () => unawaited(
                                          _pickAttachments(images: true)),
                                      icon: Icon(Icons.image_outlined,
                                          size: 18, color: context.subtle),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Align(
                                        alignment: Alignment.centerRight,
                                        child: MotionPressable(
                                            child: mobileModelPill),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    SizedBox.square(
                                      dimension: 34,
                                      child: IconButton(
                                        tooltip: _busy ? '停止' : '发送',
                                        padding: EdgeInsets.zero,
                                        style: IconButton.styleFrom(
                                          backgroundColor: context.ink,
                                          foregroundColor: context.canvas,
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(11),
                                          ),
                                        ),
                                        onPressed: _busy ? _stop : _send,
                                        icon: Icon(
                                          _busy
                                              ? Icons.stop_outlined
                                              : Icons.arrow_upward_rounded,
                                          size: 18,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      );
                    }

                    // ───── PC 电脑端：方案 A（输入框内仅 + 和 ↑，正下方独立极简底条）─────
                    final modelPill = Builder(
                      builder: (anchor) => TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: context.ink,
                          backgroundColor: context.chip,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          minimumSize: const Size(34, 30),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: const StadiumBorder(),
                        ),
                        onPressed: () => _chooseModel(anchor),
                        child: Text(
                          '${resolved == null ? "选择模型" : _config.modelDisplayName(resolved.$2)} · ${_config.reasoningLabel}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                    );
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          key: const ValueKey('any-input-box'),
                          margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                          padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
                          decoration: BoxDecoration(
                            color: context.isDark
                                ? const Color(0xff141414)
                                : Colors.white,
                            borderRadius: BorderRadius.circular(24),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.06),
                                blurRadius: 16,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (attachmentsChip != null) attachmentsChip,
                              if (skillMenu != null) skillMenu,
                              TextField(
                                controller: _input,
                                focusNode: _inputFocus,
                                minLines: 2,
                                maxLines: 6,
                                onChanged: (v) {
                                  widget.appState.draftStore
                                      .write(_draftKey, v);
                                  setState(() => _selectedSkill = 0);
                                },
                                onSubmitted: (_) => _send(),
                                textInputAction: TextInputAction.newline,
                                decoration: InputDecoration(
                                  hintText: '与 $name 对话',
                                  filled: false,
                                  contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 10),
                                  border: InputBorder.none,
                                  enabledBorder: InputBorder.none,
                                  focusedBorder: InputBorder.none,
                                ),
                              ),
                              Row(
                                children: [
                                  PopupMenuButton<bool>(
                                    tooltip: '添加附件',
                                    icon: const Icon(Icons.add_rounded),
                                    onSelected: (images) => unawaited(
                                        _pickAttachments(images: images)),
                                    itemBuilder: (_) => const [
                                      PopupMenuItem(
                                          value: true, child: Text('发送图片')),
                                      PopupMenuItem(
                                          value: false, child: Text('发送文件')),
                                    ],
                                  ),
                                  const Spacer(),
                                  MotionPressable(
                                    child: IconButton.filled(
                                        tooltip: _busy ? '停止' : '发送',
                                        onPressed: _busy ? _stop : _send,
                                        icon: Icon(_busy
                                            ? Icons.stop_outlined
                                            : Icons.arrow_upward_rounded)),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          key: const ValueKey('any-bottom-strip'),
                          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerLeft,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        _access(),
                                        if (_workMode) ...[
                                          const SizedBox(width: 12),
                                          _telemetry(recentTokens),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              if (_workMode) ...[
                                buildRewindBtn(),
                                const SizedBox(width: 6),
                              ],
                              ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 260),
                                child: modelPill,
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  }),
                ],
              ),
            ),
          ),
        );

        final side = _WorkHistory(
            sessions: _sessions,
            active: sessionId,
            busy: _busy,
            select: _selectWork,
            delete: _deleteWork);
        if (_desktopLayout) {
          final open = _workMode && _sessions.expanded;
          final layout = CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.keyN, control: true):
                    _shortcutNew,
                const SingleActivator(LogicalKeyboardKey.keyN, meta: true):
                    _shortcutNew,
              },
              child: Focus(
                  autofocus: true,
                  child: LayoutBuilder(builder: (context, box) {
                    final width = (box.maxWidth * .31).clamp(194.0, 270.0);
                    return Row(children: [
                      AnimatedContainer(
                          duration: motionDurationOf(context),
                          curve: motionCurveOf(context),
                          width: open ? width : 0,
                          child: ClipRect(
                              child: OverflowBox(
                                  alignment: Alignment.centerLeft,
                                  minWidth: width,
                                  maxWidth: width,
                                  child:
                                      open ? side : const SizedBox.shrink()))),
                      Expanded(child: body)
                    ]);
                  })));
          if (widget.embedded) return layout;
          return Scaffold(backgroundColor: context.canvas, body: layout);
        }
        return Scaffold(
            key: _drawerKey,
            backgroundColor: context.canvas,
            body: body,
            drawerEnableOpenDragGesture: true,
            drawer: _workMode
                ? Drawer(
                    width: MediaQuery.sizeOf(context).width * .8,
                    child: SafeArea(child: side))
                : null);
      },
    );
  }
}

/// 工作模式左上角的对话列表图标：三根逐渐缩短的横杠。
class _WorkListIcon extends StatelessWidget {
  const _WorkListIcon();

  @override
  Widget build(BuildContext context) {
    Widget bar(double width) => Container(
          width: width,
          height: 2.2,
          margin: const EdgeInsets.symmetric(vertical: 1.7),
          decoration: BoxDecoration(
            color: context.ink,
            borderRadius: BorderRadius.circular(2),
          ),
        );
    return SizedBox(
      width: 24,
      height: 24,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [bar(20), bar(14), bar(8)],
        ),
      ),
    );
  }
}

class _QuickReplies extends StatefulWidget {
  const _QuickReplies(
      {required this.block,
      required this.enabled,
      required this.focus,
      required this.send});
  final AnyQuickReplyBlock block;
  final bool enabled;
  final VoidCallback focus;
  final ValueChanged<String> send;

  @override
  State<_QuickReplies> createState() => _QuickRepliesState();
}

class _QuickRepliesState extends State<_QuickReplies> {
  final selected = <String>{};
  bool sent = false;

  void submit() {
    if (sent || !widget.enabled || selected.isEmpty) return;
    setState(() => sent = true);
    widget.send(widget.block.options
        .where((o) => selected.contains(o.id))
        .map((o) => o.value)
        .join('、'));
  }

  @override
  Widget build(BuildContext context) {
    final block = widget.block;
    final ink = Theme.of(context).colorScheme.onSurface;
    Widget pill(String label, bool checked, VoidCallback? tap) {
      final enabled = widget.enabled && !sent && tap != null;
      return MotionPressable(
        child: OutlinedButton(
          onPressed: enabled ? tap : null,
          style: OutlinedButton.styleFrom(
            foregroundColor: ink,
            disabledForegroundColor: ink.withValues(alpha: checked ? .75 : .45),
            backgroundColor: ink.withValues(alpha: checked ? .12 : .025),
            side: BorderSide(color: ink.withValues(alpha: checked ? .5 : .18)),
            shape: const StadiumBorder(),
            padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 13),
            minimumSize: const Size(0, 52),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (checked) const Icon(Icons.check, size: 16),
            Flexible(child: Text(label)),
          ]),
        ),
      );
    }

    return TweenAnimationBuilder<double>(
      duration: motionDurationOf(context),
      tween: Tween(begin: 0, end: 1),
      builder: (context, t, child) => Opacity(
          opacity: kMotionOpacityCurve.transform(t),
          child: Transform.translate(
              offset: Offset(0, 8 * (1 - kMotionCurve.transform(t))),
              child: child)),
      child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (block.prompt.isNotEmpty) Text(block.prompt),
            Wrap(spacing: 16, runSpacing: 16, children: [
              for (final o in block.options)
                pill(o.label, selected.contains(o.id), () {
                  if (!widget.enabled || sent) return;
                  if (o.allowCustomInput) return widget.focus();
                  setState(() {
                    // 两段式：点选只改选中集，单选替换、多选切换；
                    // 点「发送所选」才真正发送（单选不再点击即发送）。
                    if (block.multiSelect) {
                      if (!selected.add(o.id)) selected.remove(o.id);
                    } else {
                      selected
                        ..clear()
                        ..add(o.id);
                    }
                  });
                }),
              pill('发送所选', false, selected.isEmpty ? null : submit),
            ]),
          ])),
    );
  }
}

class _MessageBubble extends StatefulWidget {
  const _MessageBubble({
    super.key,
    this.onAction,
    required this.mine,
    required this.content,
    this.pendingActions = const [],
    this.onConfirmAction,
    this.onQuote,
  });

  final VoidCallback? onAction;
  final bool mine;
  final String content;
  final List<AnyPendingAction> pendingActions;
  final void Function(AnyPendingAction action, bool execute)? onConfirmAction;
  final void Function(String text)? onQuote;

  @override
  State<_MessageBubble> createState() => _MessageBubbleState();
}

class _MessageBubbleState extends State<_MessageBubble> {
  @override
  Widget build(BuildContext context) {
    final mine = widget.mine;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Column(
            crossAxisAlignment:
                mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
              Container(
                margin: const EdgeInsets.symmetric(vertical: 5),
                padding:
                    const EdgeInsets.symmetric(vertical: 11, horizontal: 14),
                decoration: BoxDecoration(
                  color: mine ? context.ink : Colors.transparent,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!mine)
                      WorkMarkdown(widget.content)
                    else
                      SelectableText(
                        widget.content,
                        style: TextStyle(
                          color: mine ? context.canvas : context.ink,
                          height: 1.45,
                        ),
                        // T50 修复：① 选中文字后，在系统自带的复制/全选菜单里再加一个"引用"按钮，
                        // 点了就把选中内容送回输入框（参照 opencode 的做法）。
                        contextMenuBuilder: (menuContext, editableTextState) {
                          final selection =
                              editableTextState.textEditingValue.selection;
                          final selected = selection.textInside(
                              editableTextState.textEditingValue.text);
                          final items = List<ContextMenuButtonItem>.of(
                            editableTextState.contextMenuButtonItems,
                          );
                          if (widget.onQuote != null &&
                              selected.trim().isNotEmpty) {
                            items.add(ContextMenuButtonItem(
                              label: '引用',
                              onPressed: () {
                                ContextMenuController.removeAny();
                                widget.onQuote!(selected);
                              },
                            ));
                          }
                          return AdaptiveTextSelectionToolbar.buttonItems(
                            anchors: editableTextState.contextMenuAnchors,
                            buttonItems: items,
                          );
                        },
                      ),
                    // T50 修复：② 原来整个聊天界面没有任何复制按钮，只能靠系统选中菜单；
                    // 这里加一个一直可见的小复制按钮，点一下整条消息文字直接进剪贴板。
                    if (!mine && widget.pendingActions.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      for (final action in widget.pendingActions)
                        Container(
                          margin: const EdgeInsets.only(top: 6),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: context.canvas,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: context.line),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                action.summary,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: context.ink,
                                ),
                              ),
                              const SizedBox(height: 6),
                              if (action.status == 'pending')
                                Row(
                                  children: [
                                    FilledButton(
                                      onPressed: () => widget.onConfirmAction
                                          ?.call(action, true),
                                      child: const Text('确认执行'),
                                    ),
                                    const SizedBox(width: 8),
                                    TextButton(
                                      onPressed: () => widget.onConfirmAction
                                          ?.call(action, false),
                                      child: const Text('取消'),
                                    ),
                                  ],
                                )
                              else
                                Text(
                                  '${action.status == 'done' ? '已执行' : action.status == 'cancelled' ? '已取消' : '失败'}：${action.resultText}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: context.subtle,
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                    tooltip: '复制',
                    icon: const Icon(Icons.copy_outlined, size: 17),
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: widget.content))),
                if (!mine && widget.onAction != null)
                  IconButton(
                      tooltip: '加入收藏夹',
                      icon: const Icon(Icons.bookmark_border, size: 18),
                      onPressed: widget.onAction)
              ])
            ]),
      ),
    );
  }
}

class _WorkHistory extends StatefulWidget {
  const _WorkHistory(
      {required this.sessions,
      required this.active,
      required this.busy,
      required this.select,
      required this.delete});
  final AnySessionStore sessions;
  final String active;
  final bool busy;
  final Future<void> Function(String?) select;
  final Future<void> Function(AnySession) delete;
  @override
  State<_WorkHistory> createState() => _WorkHistoryState();
}

class _WorkHistoryState extends State<_WorkHistory> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _rename(AnySession s) async {
    var draft = s.title;
    final ok = await showMotionDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名对话'),
        content: TextFormField(
            initialValue: s.title,
            onChanged: (value) => draft = value,
            autofocus: true,
            maxLength: 40),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('保存')),
        ],
      ),
    );
    final title = draft.trim();
    if (ok == true && title.isNotEmpty) {
      await widget.sessions.renameSession(s.id, title);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final groups = <String, List<AnySession>>{};
    for (final s in widget.sessions.searchWorkSessions(_search.text)) {
      final d = s.updatedAt.toLocal();
      final age = DateTime.utc(today.year, today.month, today.day)
          .difference(DateTime.utc(d.year, d.month, d.day))
          .inDays;
      final group = s.pinned
          ? '置顶'
          : age <= 0
              ? '今天'
              : age == 1
                  ? '昨天'
                  : age < 7
                      ? '7天内'
                      : '更早';
      (groups[group] ??= []).add(s);
    }
    return Material(
        color: context.surface,
        child: Column(children: [
          Padding(
              padding: const EdgeInsets.all(10),
              child: Column(children: [
                ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.add),
                    title: const Text('新建对话'),
                    onTap: () => widget.select(null)),
                TextField(
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                        isDense: true,
                        prefixIcon: Icon(Icons.search),
                        hintText: '搜索对话')),
              ])),
          Expanded(
              child: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  children: [
                if (groups.isEmpty) const Center(child: Text('没有匹配的对话')),
                for (final g in groups.entries) ...[
                  Padding(
                      padding: const EdgeInsets.fromLTRB(10, 15, 4, 6),
                      child: Text(g.key,
                          style:
                              TextStyle(color: context.subtle, fontSize: 12))),
                  for (final s in g.value)
                    ListTile(
                        key: ValueKey('history-${s.id}'),
                        dense: true,
                        contentPadding: const EdgeInsets.only(left: 10),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                        selected: s.id == widget.active,
                        selectedTileColor: context.chip,
                        title: Text(s.title,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        onTap: () => widget.select(s.id),
                        trailing: PopupMenuButton<String>(
                            icon: const Icon(Icons.more_horiz),
                            onSelected: (v) async {
                              if (v == 'pin') {
                                await widget.sessions.togglePin(s.id);
                              }
                              if (v == 'name') {
                                await _rename(s);
                              }
                              if (v == 'delete') {
                                await widget.delete(s);
                              }
                            },
                            itemBuilder: (_) => [
                                  PopupMenuItem(
                                      value: 'pin',
                                      child: Text(s.pinned ? '取消置顶' : '置顶')),
                                  const PopupMenuItem(
                                      value: 'name', child: Text('重命名')),
                                  const PopupMenuItem(
                                      value: 'delete', child: Text('删除'))
                                ]))
                ]
              ]))
        ]));
  }
}

class _InfinityMark extends StatefulWidget {
  const _InfinityMark({this.animated = false, this.large = false});
  final bool large;
  final bool animated;
  @override
  State<_InfinityMark> createState() => _InfinityMarkState();
}

class _InfinityMarkState extends State<_InfinityMark>
    with SingleTickerProviderStateMixin {
  late final controller = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 2250));
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.animated && !MediaQuery.disableAnimationsOf(context)) {
      controller.repeat();
    } else {
      controller.stop();
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
      label: widget.animated ? '思考中' : 'Any',
      child: CustomPaint(
          size: widget.large ? const Size(112, 56) : const Size(28, 14),
          painter: _InfinityPainter(
              controller, context.ink, controller.isAnimating)));
}

class _InfinityPainter extends CustomPainter {
  _InfinityPainter(this.clock, this.color, this.moving) : super(repaint: clock);
  final Animation<double> clock;
  final Color color;
  final bool moving;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 62, size.height / 34);
    final path = Path()
      ..moveTo(31, 17)
      ..cubicTo(68, -30, 68, 64, 31, 17)
      ..cubicTo(-6, -30, -6, 64, 31, 17)
      ..close();
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = size.height > 20 ? 1.7 : 3.1
      ..color = color.withValues(alpha: moving ? 0.16 : 1);
    canvas.drawPath(path, paint);
    if (!moving) {
      canvas.restore();
      return;
    }
    final m = path.computeMetrics().first;
    final d = clock.value * m.length;
    final end = d + .53 * m.length;
    paint.color = color;
    canvas.drawPath(m.extractPath(d, end), paint);
    if (end > m.length) {
      canvas.drawPath(m.extractPath(0, end - m.length), paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_InfinityPainter old) =>
      old.color != color || old.moving != moving;
}

class EffortTrack extends StatelessWidget {
  const EffortTrack({super.key, required this.index, required this.onChange});
  final int index;
  final ValueChanged<int> onChange;
  @override
  Widget build(BuildContext context) => Semantics(
      label: '推理强度',
      value: anyReasoningEffortOptions[index].$2,
      increasedValue:
          index < 4 ? anyReasoningEffortOptions[index + 1].$2 : null,
      decreasedValue:
          index > 0 ? anyReasoningEffortOptions[index - 1].$2 : null,
      onIncrease: index < 4 ? () => onChange(index + 1) : null,
      onDecrease: index > 0 ? () => onChange(index - 1) : null,
      child: LayoutBuilder(builder: (context, b) {
        final span = b.maxWidth - 28;
        void select(double x) {
          final v = ((x - 14) * 4 / span).round().clamp(0, 4);
          onChange(v);
        }

        return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => select(d.localPosition.dx),
            onHorizontalDragUpdate: (d) => select(d.localPosition.dx),
            child: SizedBox(
                height: 48,
                child: Stack(alignment: Alignment.center, children: [
                  Container(
                      height: 28,
                      decoration: BoxDecoration(
                          color: context.ink.withValues(alpha: .14),
                          borderRadius: BorderRadius.circular(16))),
                  for (int i = 0; i < 5; i++)
                    Positioned(
                        left: 12 + span * i / 4,
                        child: Container(
                            width: 4,
                            height: 4,
                            decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: context.subtle))),
                  AnimatedPositioned(
                      duration: const Duration(milliseconds: 270),
                      curve: Curves.easeOutBack,
                      left: span * index / 4,
                      child: const DecoratedBox(
                          decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.white,
                              boxShadow: [
                                BoxShadow(blurRadius: 5, color: Colors.black26)
                              ]),
                          child: SizedBox.square(dimension: 28))),
                ])));
      }));
}
