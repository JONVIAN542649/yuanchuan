import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageFilter;
import 'dart:typed_data' show BytesBuilder;

// ignore: deprecated_member_use
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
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
import '../theme/app_theme.dart';
import '../theme/smooth_scroll.dart';
import 'any_settings_page.dart';

/// 独立「Any」页面（双端统一）：
/// - 左：模式切换胶囊（助理 / 工作）与工作模式历史会话列表；
/// - 中：居中自定义助手名（默认 Any）；
/// - 右：AI 设置图标（多供应商/拉取模型/记忆库）。
/// - 助理模式始终唯一长期会话（无新建入口）；工作模式每次进入默认新建对话 + 招呼语。
class AiAssistantPage extends StatefulWidget {
  const AiAssistantPage({
    required this.appState,
    this.embedded = false,
    this.onBack,
    super.key,
  });

  final AppState appState;
  final bool embedded;
  final VoidCallback? onBack;

  @override
  State<AiAssistantPage> createState() => _AiAssistantPageState();
}

class _AiAssistantPageState extends State<AiAssistantPage> {
  final _executing = <String>{};
  final _input = TextEditingController();
  // T51 修复：发完一条消息后输入框原来没有任何回焦逻辑，必须用户自己再点一下才能继续打字。
  final _inputFocus = FocusNode();
  // T51 修复：聊天消息列表原来没用 SmoothScrollController，鼠标滚轮会一格一格硬跳。
  final _chatScroll = SmoothScrollController();

  // 修复 CI 报错：_workMode 字段声明丢了，但全文件一直在用（_draftKey、_newWorkSession 等）。
  // 助理模式是默认进入的模式，所以默认 false。
  final _drawerKey = GlobalKey<ScaffoldState>();
  bool _workMode = false;
  String _activeSessionId = AnySessionStore.assistantId;
  AnyModelRef? _overrideModel;
  bool _busy = false;
  String _streamingText = '';
  final List<AnyAttachment> _attachments = [];

  bool get _desktopLayout =>
      Platform.isWindows && !widget.appState.gateway.isAndroid;
  AnyConfigStore get _config => widget.appState.anyConfig;
  AnySessionStore get _sessions => widget.appState.anySessions;
  ReminderStore get _reminderStore =>
      widget.appState.aiReminderStore ?? reminderStore;

  String get _draftKey =>
      _workMode ? 'any:work:$_activeSessionId' : 'any:assistant';

  AnyCancellation? _cancel;
  String? _computer;
  final _toolEvents = <String>[];
  final _toolHistory = <String, List<String>>{};
  Widget _toolCard(String s) => Card(
      child: ListTile(
          dense: true,
          leading: const Icon(Icons.build_outlined, size: 16),
          title: Text(s)));
  bool _following = true;
  final _paint = ValueNotifier<int>(0);
  final _thoughts = <String, String>{};
  String _thought = '', _shown = '';
  int? _frame;
  void _cancelFrame() {
    if (_frame != null) {
      WidgetsBinding.instance.cancelFrameCallbackWithId(_frame!);
    }
    _frame = null;
  }

  void _drawNext() {
    if (_frame != null || !mounted) return;
    _frame = WidgetsBinding.instance.scheduleFrameCallback((_) {
      _frame = null;
      if (!mounted || !_busy) return;
      final rest = _streamingText.length - _shown.length;
      if (rest > 0) {
        var end = _shown.length + (rest / 6).ceil().clamp(1, rest);
        if (end < _streamingText.length &&
            (_streamingText.codeUnitAt(end) & 0xfc00) == 0xdc00) {
          end++;
        }
        _shown = _streamingText.substring(0, end);
      }
      _paint.value++;
      _follow();
      if (_shown.length < _streamingText.length) _drawNext();
    });
  }

  Widget _reasoning(String text, bool active, [String? id]) => ExpansionTile(
          key: ValueKey(id ?? "active-thought"),
          initiallyExpanded: active,
          tilePadding: EdgeInsets.zero,
          minTileHeight: 42,
          title: Row(children: [
            _InfinityMark(animated: active),
            const SizedBox(width: 8),
            Text(active ? '思考中' : '思考过程', style: const TextStyle(fontSize: 13))
          ]),
          children: [
            Align(
                alignment: Alignment.centerLeft,
                child: Text(
                    active && text.length > 100
                        ? text.substring(text.length - 100)
                        : text,
                    maxLines: active ? 3 : null,
                    style: TextStyle(color: context.subtle, fontSize: 13)))
          ]);

  AnyHarness get _harness {
    final token = _cancel;
    return AnyHarness(
        cancellation: token,
        desktopTools: Platform.isWindows,
        autoExecute: _config.autoExecute,
        directEdits: true,
        completion: widget.appState.anyCompletion ??
            (provider, model, request, {onDelta}) => defaultAnyCompletion(
                provider, model, request,
                onDelta: onDelta, cancellation: token));
  }

  Future<void> _stop() async {
    final text = _streamingText;
    _cancel?.stop();
    _cancel = null;
    _cancelFrame();
    setState(() {
      _busy = false;
      _streamingText = '';
    });
    if (text.isNotEmpty || _thought.isNotEmpty || _toolEvents.isNotEmpty) {
      final stoppedId = 'stopped-${DateTime.now().microsecondsSinceEpoch}';
      if (_thought.isNotEmpty) _thoughts[stoppedId] = _thought;
      if (_toolEvents.isNotEmpty) {
        _toolHistory[stoppedId] = List.of(_toolEvents);
      }
      await _sessions.appendMessage(
          _activeSessionId,
          AnyChatMessage(
              id: stoppedId,
              role: 'assistant',
              content: text.isEmpty ? '已停止' : text,
              timestamp: DateTime.now()));
    }
  }

  Future<void> _rewind(AnyChatMessage m) async {
    if (_busy) return;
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
    showDialog<void>(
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
      );

  @override
  void initState() {
    super.initState();
    _chatScroll.addListener(_trackPosition);
    _restoreDraft();
    if (_config.workMode) {
      final last = _sessions.workSessions.firstOrNull;
      if (last == null) {
        unawaited(_newWorkSession());
      } else {
        _activeSessionId = last.id;
        _workMode = true;
        _restoreDraft();
        _follow();
      }
    } else {
      _follow();
    }
  }

  @override
  void dispose() {
    _cancel?.stop();
    _cancelFrame();
    unawaited(widget.appState.draftStore.flush());
    _input.dispose();
    _inputFocus.dispose();
    _paint.dispose();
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
    if (_busy) return;
    await widget.appState.draftStore.flush();
    final created = await _sessions.createWorkSession();
    if (!mounted) return;
    setState(() {
      _workMode = true;
      _activeSessionId = created.id;
      _attachments.clear();
      _overrideModel = null;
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
    if (_busy) return;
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

  Future<void> _switchMode(bool workMode) async {
    if (_busy || _workMode == workMode) return;
    await widget.appState.draftStore.flush();
    await _config.setWorkMode(workMode);
    if (!mounted) return;
    _overrideModel = null;
    _attachments.clear();
    if (workMode) {
      final created = _sessions.workSessions.firstOrNull ??
          await _sessions.createWorkSession();
      if (!mounted) return;
      setState(() {
        _workMode = true;
        _activeSessionId = created.id;
      });
    } else {
      setState(() {
        _workMode = false;
        _activeSessionId = AnySessionStore.assistantId;
      });
    }
    _restoreDraft();
    _following = true;
    _lastOffset = null;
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
    if (_busy) return;
    _drawerKey.currentState?.closeDrawer();
    if (id == null) {
      await _newWorkSession();
      return;
    }
    await widget.appState.draftStore.flush();
    if (!mounted || _sessions.sessionById(id) == null) return;
    setState(() {
      _activeSessionId = id;
      _overrideModel = null;
      _attachments.clear();
      _following = true;
      _lastOffset = null;
    });
    _restoreDraft();
    _follow();
  }

  Future<void> _deleteWork(AnySession item) async {
    final list = _sessions.workSessions;
    final index = list.indexWhere((e) => e.id == item.id);
    if (index < 0 || _busy) return;
    final ok = await showDialog<bool>(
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
    if (!mounted || ok != true || _busy) return;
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

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AnySettingsPage(
          configStore: _config,
          memoryStore: widget.appState.anyMemory,
        ),
      ),
    );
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

  Future<void> _send() async {
    final text = _input.text.trim();
    if (_busy || (text.isEmpty && _attachments.isEmpty)) return;
    final resolved = _currentModel();
    final sessionId =
        _workMode ? _activeSessionId : AnySessionStore.assistantId;
    final now = DateTime.now();
    final attachments = List<AnyAttachment>.of(_attachments);

    _input.clear();
    // T51 修复：清空输入框后立刻把焦点带回去，不用再手动点一下才能继续打字。
    _inputFocus.requestFocus();
    final token = _cancel = AnyCancellation();
    token.onThought = (s) {
      if (!mounted || token.stopped) return;
      _thought += s;
      _drawNext();
    };
    _following = true;
    _lastOffset = null;
    setState(() {
      _toolEvents.clear();
      _attachments.clear();
      _busy = true;
      _shown = _streamingText = _thought = '';
    });
    _follow();
    widget.appState.draftStore.clear(_draftKey);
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
                'dataUrl': a.dataUrl
              }
          ],
          id: 'u-${now.microsecondsSinceEpoch}',
          role: 'user',
          content: displayText,
          timestamp: now,
        ),
      );

      if (!mounted || token.stopped) return;
      _follow();
      final app = widget.appState;
      final target = _computer;
      void delta(String s) {
        if (!mounted || token.stopped) return;
        _streamingText += s;
        _drawNext();
      }

      void tool(String s) {
        if (!mounted || token.stopped) return;
        _toolEvents.add(s);
        _drawNext();
      }

      final work = _workMode &&
          app.anyCompletion == null &&
          attachments.every((a) => a.text != null);
      if (_workMode && !work && attachments.isNotEmpty) {
        tool('含图片的对话使用本机模型');
      }
      final task = [
        text,
        for (final a in attachments)
          if (a.text != null) '附件 · ${a.name}\n${a.text}'
      ].join('\n');
      final historyBefore = _sessions
              .sessionById(sessionId)
              ?.messages
              .reversed
              .skip(1)
              .take(10)
              .toList()
              .reversed ??
          [];
      final prompt = [
        for (final m in historyBefore) '${m.role}: ${m.content}',
        task
      ].join('\n');
      String? answer;
      if (work && target != null && !_desktopLayout) {
        if (task.length > 64000) throw const FormatException('远程任务过长，请缩短文本或附件');
        final channel = app.onlineDevices.any((d) => d.device.id == target)
            ? await app.transferManager
                .openAnyChannel(target)
                .catchError((_) => null)
            : null;
        if (channel != null) {
          answer = await sendAnyTask(channel, task, _config.reasoningEffort,
              token, delta, tool, (s) => app.confirmAny('允许电脑执行？', s));
        } else {
          tool('电脑离线，已切换到本机对话');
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
            auto: _config.autoExecute,
            delta: delta,
            tool: tool);
      }
      final result = answer != null
          ? AnyTurnResult(content: answer)
          : await _harness.runTurn(
              provider: resolved!.$1,
              modelId: resolved.$2,
              assistantName: _config.assistantName,
              workMode: _workMode,
              history: prior,
              userText: text,
              ctx: _toolContext,
              reasoningEffort: _config.reasoningEffort,
              attachments: attachments,
              onDelta: (delta) {
                if (!mounted || token.stopped) return;
                _streamingText += delta;
                _drawNext();
              },
            );
      if (token.stopped || !mounted) return;
      final id = 'a-${DateTime.now().microsecondsSinceEpoch}';
      if (_thought.isNotEmpty) _thoughts[id] = _thought;
      if (_toolEvents.isNotEmpty) _toolHistory[id] = List.of(_toolEvents);
      await _sessions.appendMessage(
        sessionId,
        AnyChatMessage(
          id: id,
          role: 'assistant',
          content: result.content,
          timestamp: DateTime.now(),
          evidence: result.evidence,
          pendingActions: result.pendingActions,
        ),
      );
    } catch (e) {
      if (token.stopped) return;
      await _sessions.appendMessage(
        sessionId,
        AnyChatMessage(
          id: 'a-${DateTime.now().microsecondsSinceEpoch}',
          role: 'assistant',
          content: '请求失败：$e',
          timestamp: DateTime.now(),
        ),
      );
    } finally {
      if (mounted && !token.stopped) {
        _cancelFrame();
        _cancel = null;
        _follow();
        setState(() {
          _busy = false;
          _streamingText = '';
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
    if (previous == null) return;
    if (p.pixels < previous && p.extentAfter > 0) {
      _following = false;
    }
    if (p.pixels > previous && p.extentAfter <= 40) {
      _following = true;
    }
  }

  bool _queuedFollow = false;
  void _follow() {
    if (!_following || _queuedFollow) return;
    _queuedFollow = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queuedFollow = false;
      if (!mounted || !_chatScroll.hasClients || !_following) return;
      final p = _chatScroll.position;
      if (p.extentAfter > .5) {
        p.jumpTo(p.maxScrollExtent);
        _follow();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_config, _sessions]),
      builder: (context, _) {
        final name = _config.assistantName;
        final sessionId =
            _workMode ? _activeSessionId : AnySessionStore.assistantId;
        final session =
            _sessions.sessionById(sessionId) ?? _sessions.assistantSession;
        final messages = session.messages;

        final resolved = _currentModel();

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
                    if (_workMode) ...[
                      if (!_desktopLayout)
                        PopupMenuButton<String>(
                            enabled: !_busy,
                            tooltip: '执行设备',
                            icon: Icon(_computer == null
                                ? Icons.smartphone
                                : Icons.desktop_windows_outlined),
                            onSelected: (s) => setState(
                                () => _computer = s.isEmpty ? null : s),
                            itemBuilder: (_) => [
                                  CheckedPopupMenuItem(
                                      value: '',
                                      checked: _computer == null,
                                      child: const Text('本机对话')),
                                  for (final d in widget.appState.onlineDevices)
                                    if (d.device.platform.toLowerCase() ==
                                        'windows')
                                      CheckedPopupMenuItem(
                                          value: d.device.id,
                                          checked: _computer == d.device.id,
                                          child: Text(d.device.name))
                                ]),
                      IconButton(
                        tooltip: '工作对话列表',
                        onPressed: _busy ? null : _openWorkSessions,
                        icon: const _WorkListIcon(),
                      ),
                      IconButton(
                        tooltip: '新建对话',
                        onPressed: _busy ? null : _newWorkSession,
                        icon: Icon(Icons.add_comment_outlined,
                            color: context.ink),
                      ),
                    ],
                    const Spacer(),
                    Tooltip(
                      message: _workMode ? '切到助手模式' : '切到工作模式',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(999),
                        onTap: _busy
                            ? null
                            : () => unawaited(_switchMode(!_workMode)),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 7),
                          decoration: BoxDecoration(
                            color: context.surface,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: context.line),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _workMode ? '工作模式' : '助手模式',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: context.ink,
                                ),
                              ),
                            ],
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
                        : NotificationListener<ScrollMetricsNotification>(
                            onNotification: (n) {
                              if (n.depth == 0) _follow();
                              return false;
                            },
                            child: NotificationListener<UserScrollNotification>(
                                onNotification: (n) {
                                  if (n.depth == 0) {
                                    if (n.direction ==
                                        ScrollDirection.forward) {
                                      _following = false;
                                    } else if (n.direction ==
                                            ScrollDirection.reverse ||
                                        n.metrics.extentAfter <= 40) {
                                      _following = n.metrics.extentAfter <= 40;
                                    }
                                  }
                                  return false;
                                },
                                child: ListView(
                                  key: ValueKey(sessionId),
                                  controller: _chatScroll,
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 12, 16, 12),
                                  children: [
                                    for (final m in messages) ...[
                                      for (final event in _toolHistory[m.id] ??
                                          const <String>[])
                                        _toolCard(event),
                                      if (_thoughts.containsKey(m.id))
                                        _reasoning(
                                            _thoughts[m.id]!, false, m.id),
                                      _MessageBubble(
                                        key: ValueKey(m.id),
                                        onAction: _busy
                                            ? null
                                            : () async {
                                                if (m.role == 'user') {
                                                  await _rewind(m);
                                                  return;
                                                }
                                                await widget.appState.chatStore
                                                    .favoriteReply(
                                                        m.id, m.content);
                                                if (context.mounted) {
                                                  ScaffoldMessenger.of(context)
                                                      .showSnackBar(
                                                          const SnackBar(
                                                              content: Text(
                                                                  '已加入收藏夹')));
                                                }
                                              },
                                        mine: m.role == 'user',
                                        content: m.content,
                                        pendingActions: m.pendingActions,
                                        onQuote: _quoteSelection,
                                        onConfirmAction: (action, execute) =>
                                            unawaited(_confirmAction(sessionId,
                                                m.id, action, execute)),
                                      ),
                                    ],
                                    if (_busy)
                                      ValueListenableBuilder<int>(
                                          valueListenable: _paint,
                                          builder: (context, _, child) =>
                                              Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    for (final event
                                                        in _toolEvents)
                                                      _toolCard(event),
                                                    if (_thought.isNotEmpty)
                                                      _reasoning(_thought, true)
                                                    else if (_shown.isEmpty)
                                                      const Row(children: [
                                                        _InfinityMark(
                                                            animated: true),
                                                        SizedBox(width: 8),
                                                        Text('思考中')
                                                      ]),
                                                    if (_shown.isNotEmpty)
                                                      Text(_shown,
                                                          style:
                                                              const TextStyle(
                                                                  height: 1.5)),
                                                  ])),
                                  ],
                                ))),
                  ),
                  Container(
                    margin: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                    padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
                    decoration: BoxDecoration(
                        color: _desktopLayout
                            ? (context.isDark
                                ? const Color(0xff141414)
                                : Colors.white)
                            : Color.alphaBlend(
                                context.ink.withValues(alpha: 0.04),
                                context.surface),
                        borderRadius: BorderRadius.circular(24),
                        boxShadow: [
                          BoxShadow(
                              color: Colors.black.withValues(alpha: 0.06),
                              blurRadius: 16,
                              offset: const Offset(0, 4))
                        ]),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (_attachments.isNotEmpty)
                            Padding(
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
                                      onDeleted: _busy
                                          ? null
                                          : () => setState(
                                              () => _attachments.removeAt(i)),
                                    ),
                                ],
                              ),
                            ),
                          TextField(
                              controller: _input,
                              focusNode: _inputFocus,
                              minLines: 2,
                              maxLines: 4,
                              onChanged: (v) => widget.appState.draftStore
                                  .write(_draftKey, v),
                              onSubmitted: (_) => _send(),
                              textInputAction: TextInputAction.send,
                              decoration: InputDecoration(
                                  hintText: '与 $name 对话',
                                  filled: false,
                                  contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 10),
                                  border: InputBorder.none,
                                  enabledBorder: InputBorder.none,
                                  focusedBorder: InputBorder.none)),
                          Row(children: [
                            PopupMenuButton<bool>(
                                tooltip: '添加附件',
                                enabled: !_busy,
                                icon: const Icon(Icons.add_rounded),
                                onSelected: (images) =>
                                    unawaited(_pickAttachments(images: images)),
                                itemBuilder: (_) => const [
                                      PopupMenuItem(
                                          value: true, child: Text('发送图片')),
                                      PopupMenuItem(
                                          value: false, child: Text('发送文件'))
                                    ]),
                            Expanded(
                                child: Align(
                                    alignment: Alignment.centerRight,
                                    child: Builder(
                                        builder: (anchor) => TextButton(
                                            style: TextButton.styleFrom(
                                                foregroundColor: context.ink,
                                                backgroundColor: context.chip,
                                                minimumSize: const Size(48, 38),
                                                shape: const StadiumBorder()),
                                            onPressed: _busy
                                                ? null
                                                : () => _chooseModel(anchor),
                                            child: Text(
                                                '${resolved == null ? "选择模型" : _config.modelDisplayName(resolved.$2)} · ${_config.reasoningLabel}',
                                                maxLines: 1,
                                                overflow:
                                                    TextOverflow.ellipsis))))),
                            const SizedBox(width: 6),
                            IconButton.filled(
                                tooltip: _busy ? '停止' : '发送',
                                onPressed: _busy ? _stop : _send,
                                icon: Icon(_busy
                                    ? Icons.stop_outlined
                                    : Icons.arrow_upward_rounded)),
                          ]),
                        ]),
                  ),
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
          final layout = LayoutBuilder(builder: (context, box) {
            final width = (box.maxWidth * .31).clamp(194.0, 270.0);
            return Row(children: [
              AnimatedContainer(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  width: open ? width : 0,
                  child: ClipRect(
                      child: OverflowBox(
                          alignment: Alignment.centerLeft,
                          minWidth: width,
                          maxWidth: width,
                          child: open ? side : const SizedBox.shrink()))),
              Expanded(child: body)
            ]);
          });
          if (widget.embedded) return layout;
          return Scaffold(backgroundColor: context.canvas, body: layout);
        }
        return Scaffold(
            key: _drawerKey,
            backgroundColor: context.canvas,
            body: body,
            drawerEnableOpenDragGesture: !_busy,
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
                      MarkdownBody(
                          data: widget.content,
                          selectable: true,
                          imageBuilder: (uri, title, alt) => Text(alt ?? '图片'))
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
                if (widget.onAction != null)
                  IconButton(
                      tooltip: mine ? '回退' : '加入收藏夹',
                      icon: Icon(
                          mine ? Icons.undo_rounded : Icons.bookmark_border,
                          size: 18),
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
    final ok = await showDialog<bool>(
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
                    onTap: widget.busy ? null : () => widget.select(null)),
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
                        onTap: widget.busy ? null : () => widget.select(s.id),
                        trailing: PopupMenuButton<String>(
                            enabled: !widget.busy,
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
