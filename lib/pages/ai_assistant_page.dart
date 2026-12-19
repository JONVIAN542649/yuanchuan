import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;


import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/transfer_models.dart';
import '../reminders/store.dart';
import '../services/any_config.dart';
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
  final _input = TextEditingController();
  // T51 修复：发完一条消息后输入框原来没有任何回焦逻辑，必须用户自己再点一下才能继续打字。
  final _inputFocus = FocusNode();
  // T51 修复：聊天消息列表原来没用 SmoothScrollController，鼠标滚轮会一格一格硬跳。
  final _chatScroll = SmoothScrollController();

  // 修复 CI 报错：_workMode 字段声明丢了，但全文件一直在用（_draftKey、_newWorkSession 等）。
  // 助理模式是默认进入的模式，所以默认 false。
  bool _workMode = false;
  String _activeSessionId = AnySessionStore.assistantId;
  AnyModelRef? _overrideModel;
  bool _busy = false;
  String _streamingText = '';
  final List<AnyAttachment> _attachments = [];

  AnyConfigStore get _config => widget.appState.anyConfig;
  AnySessionStore get _sessions => widget.appState.anySessions;
  ReminderStore get _reminderStore =>
      widget.appState.aiReminderStore ?? reminderStore;

  String get _draftKey =>
      _workMode ? 'any:work:$_activeSessionId' : 'any:assistant';

  AnyHarness get _harness => AnyHarness(
        completion: widget.appState.anyCompletion ?? defaultAnyCompletion,
      );

  AnyToolContext get _toolContext => AnyToolContext(
        reminderStore: _reminderStore,
        memoryStore: widget.appState.anyMemory,
        searchConfig: _config.search,
        scheduleStore: widget.appState.maybeScheduleStore,
        chatStore: widget.appState.maybeChatStore,
        sendToPeer: widget.appState.sendTextByPeerQuery,
        listPeers: () => [for (final d in widget.appState.devices) d.device.name],
        workspaceDir: widget.appState.anyWorkspaceDir,
      );

  @override
  void initState() {
    super.initState();
    _restoreDraft();
  }

  @override
  void dispose() {
    unawaited(widget.appState.draftStore.flush());
    _input.dispose();
    _inputFocus.dispose();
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
      _overrideModel = null;
    });
    _restoreDraft();
  }

  static const _textExtensions = {
    'txt', 'md', 'markdown', 'csv', 'tsv', 'json', 'yaml', 'yml', 'xml',
    'html', 'htm', 'log', 'dart', 'py', 'js', 'ts', 'java', 'kt', 'c', 'cpp',
    'h', 'go', 'rs', 'sh', 'bat', 'ps1', 'sql', 'ini', 'conf', 'toml', 'tex',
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
    final items = images ? await gateway.pickImages() : await gateway.pickFiles();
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
    if (workMode) {
      final created = await _sessions.createWorkSession();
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
  }

  Future<void> _openWorkSessions() async {
    final selected = await showDialog<String>(
      context: context,
      builder: (_) => _WorkSessionsDialog(sessions: _sessions),
    );
    if (selected == null || !mounted) return;
    if (selected == '__new__') {
      final created = await _sessions.createWorkSession();
      setState(() {
        _workMode = true;
        _activeSessionId = created.id;
      });
    } else {
      setState(() {
        _workMode = true;
        _activeSessionId = selected;
      });
    }
    _restoreDraft();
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
    final sessionId = _workMode ? _activeSessionId : AnySessionStore.assistantId;
    final now = DateTime.now();
    final attachments = List<AnyAttachment>.of(_attachments);

    _input.clear();
    // T51 修复：清空输入框后立刻把焦点带回去，不用再手动点一下才能继续打字。
    _inputFocus.requestFocus();
    setState(_attachments.clear);
    widget.appState.draftStore.clear(_draftKey);
    final displayText = attachments.isEmpty
        ? text
        : '$text${text.isEmpty ? '' : '\n'}${attachments.map((a) => '[附件] ${a.name}').join('\n')}';
    await _sessions.appendMessage(
      sessionId,
      AnyChatMessage(
        id: 'u-${now.microsecondsSinceEpoch}',
        role: 'user',
        content: displayText,
        timestamp: now,
      ),
    );

    if (resolved == null) {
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

    setState(() {
      _busy = true;
      _streamingText = '';
    });

    try {
      final session = _sessions.sessionById(sessionId);
      final history = session?.messages ?? const [];
      final prior = history.isEmpty ? const <AnyChatMessage>[] : history.sublist(0, history.length - 1);
      final result = await _harness.runTurn(
        provider: resolved.$1,
        modelId: resolved.$2,
        assistantName: _config.assistantName,
        workMode: _workMode,
        history: prior,
        userText: text,
        ctx: _toolContext,
        reasoningEffort: _config.reasoningEffort,
        attachments: attachments,
        onDelta: (delta) {
          if (mounted) setState(() => _streamingText += delta);
        },
      );
      await _sessions.appendMessage(
        sessionId,
        AnyChatMessage(
          id: 'a-${DateTime.now().microsecondsSinceEpoch}',
          role: 'assistant',
          content: result.content,
          timestamp: DateTime.now(),
          evidence: result.evidence,
          pendingActions: result.pendingActions,
        ),
      );
    } catch (e) {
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
      if (mounted) {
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

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_config, _sessions]),
      builder: (context, _) {
        final name = _config.assistantName;
        final sessionId =
            _workMode ? _activeSessionId : AnySessionStore.assistantId;
        final session = _sessions.sessionById(sessionId) ?? _sessions.assistantSession;
        final messages = session.messages;
        final modelOptions = _config.allModels;
        final resolved = _currentModel();

        // 标题用 Stack 叠在整行之上，左右按钮宽度不对称时也真正居中。
        final header = Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 4),
          child: SizedBox(
            height: 44,
            child: Stack(
              alignment: Alignment.center,
              children: [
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
                      IconButton(
                        tooltip: '工作对话列表',
                        onPressed: _openWorkSessions,
                        icon: const _WorkListIcon(),
                      ),
                      IconButton(
                        tooltip: '新建对话',
                        onPressed: _busy ? null : _newWorkSession,
                        icon:
                            Icon(Icons.add_comment_outlined, color: context.ink),
                      ),
                    ],
                    const Spacer(),
                    // 点一下直接切换模式：只有助理 / 工作两种，不再弹菜单。
                    Tooltip(
                      message: _workMode ? '切到助理模式' : '切到工作模式',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(999),
                        onTap: _busy ? null : () => unawaited(_switchMode(!_workMode)),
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
                              Icon(
                                _workMode
                                    ? Icons.work_outline_rounded
                                    : Icons.auto_awesome_outlined,
                                size: 14,
                                color: context.ink,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                _workMode ? '工作' : '助理',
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
                    child: messages.isEmpty && _streamingText.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.auto_awesome_outlined,
                                    size: 32,
                                    color: context.ink,
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    name,
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                      color: context.ink,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    resolved == null
                                        ? '点击右上角图标配置模型供应商后即可开始'
                                        : '支持待办管理、课表/记忆/收藏检索与多步工具调用',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: context.subtle,
                                    ),
                                    textAlign: TextAlign.center,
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
                        : ListView(
                            reverse: true,
                            controller: _chatScroll,
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                            children: [
                              if (_streamingText.isNotEmpty)
                                _MessageBubble(
                                  mine: false,
                                  content: _streamingText,
                                  onQuote: _quoteSelection,
                                ),
                              for (final m in messages.reversed)
                                _MessageBubble(
                                  mine: m.role == 'user',
                                  content: m.content,
                                  evidence: m.evidence,
                                  pendingActions: m.pendingActions,
                                  onQuote: _quoteSelection,
                                  onConfirmAction: (action, execute) =>
                                      unawaited(_confirmAction(
                                          sessionId, m.id, action, execute)),
                                ),
                            ],
                          ),
                  ),
                  if (_busy) const LinearProgressIndicator(minHeight: 2),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 12, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (modelOptions.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Row(
                              children: [
                                Flexible(
                                  child: PopupMenuButton<AnyModelRef>(
                                    tooltip: '切换当前模型',
                                    onSelected: (ref) =>
                                        setState(() => _overrideModel = ref),
                                    itemBuilder: (_) => [
                                      for (final ref in modelOptions)
                                        PopupMenuItem(
                                          value: ref,
                                          child: Text(
                                              _config.fullLabelForRef(ref)),
                                        ),
                                    ],
                                    // 修复：胶囊原来只有 10/4 内边距，点击区域约 24dp 高，
                                    // 容易点不中；用 ConstrainedBox 兜底最小 40dp。
                                    child: Container(
                                      alignment: Alignment.center,
                                      constraints: const BoxConstraints(minHeight: 40),
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 10, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: context.surface,
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        border:
                                            Border.all(color: context.line),
                                      ),
                                      child: Text(
                                        resolved == null
                                            ? '选择模型'
                                            : _config.displayLabelForRef(
                                                AnyModelRef(
                                                    providerId: resolved.$1.id,
                                                    modelId: resolved.$2)),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: context.subtle,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                // 思考强度就放在模型旁边，跟常见 AI 客户端一致。
                                PopupMenuButton<String>(
                                  tooltip: '思考强度',
                                  onSelected: (value) => unawaited(
                                      _config.setReasoningEffort(value)),
                                  itemBuilder: (_) => [
                                    for (final option in anyReasoningEffortOptions)
                                      CheckedPopupMenuItem(
                                        value: option.$1,
                                        checked: _config.reasoningEffort ==
                                            option.$1,
                                        child: Text(option.$2),
                                      ),
                                  ],
                                  child: Container(
                                    alignment: Alignment.center,
                                    constraints: const BoxConstraints(minHeight: 40),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: context.surface,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(color: context.line),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.tune_rounded,
                                            size: 13, color: context.subtle),
                                        const SizedBox(width: 4),
                                        Text(
                                          _config.reasoningLabel,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: context.subtle,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),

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
                        Row(
                          children: [
                            IconButton(
                              tooltip: '发送图片',
                              onPressed:
                                  _busy ? null : () => unawaited(_pickAttachments(images: true)),
                              icon: Icon(Icons.image_outlined,
                                  color: context.subtle),
                            ),
                            IconButton(
                              tooltip: '发送文件',
                              onPressed:
                                  _busy ? null : () => unawaited(_pickAttachments(images: false)),
                              icon: Icon(Icons.attach_file_rounded,
                                  color: context.subtle),
                            ),
                            Expanded(
                              child: TextField(
                                controller: _input,
                                focusNode: _inputFocus,
                                minLines: 1,
                                maxLines: 5,
                                onChanged: (value) => widget.appState.draftStore
                                    .write(_draftKey, value),
                                onSubmitted: (_) => _send(),
                                textInputAction: TextInputAction.send,
                                decoration: InputDecoration(
                                  hintText: '给 $name 发消息',
                                  counterText: '',
                                  filled: true,
                                  fillColor: context.surface,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 11,
                                  ),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(14),
                                    borderSide: BorderSide(color: context.line),
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(14),
                                    borderSide: BorderSide(color: context.line),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            IconButton.filled(
                              tooltip: '发送',
                              onPressed: _busy ? null : _send,
                              // T51 修复：输入/等待回复时完全没有过渡动画，切换得很生硬；
                              // 发送按钮在 _busy 时换成一个会转的小圈，至少有个「正在处理」的反馈，
                              // 并用 AnimatedSwitcher 让图标切换时带一个淡入淡出，不是一帧跳变。
                              icon: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 180),
                                child: _busy
                                    ? const SizedBox(
                                        key: ValueKey('busy'),
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2),
                                      )
                                    : const Icon(Icons.arrow_upward_rounded,
                                        key: ValueKey('send')),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        if (widget.embedded) return body;
        return Scaffold(backgroundColor: context.canvas, body: body);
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
    required this.mine,
    required this.content,
    this.evidence = const [],
    this.pendingActions = const [],
    this.onConfirmAction,
    this.onQuote,
  });

  final bool mine;
  final String content;
  final List<AnyEvidence> evidence;
  final List<AnyPendingAction> pendingActions;
  final void Function(AnyPendingAction action, bool execute)? onConfirmAction;
  final void Function(String text)? onQuote;

  @override
  State<_MessageBubble> createState() => _MessageBubbleState();
}

class _MessageBubbleState extends State<_MessageBubble> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final mine = widget.mine;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 5),
          padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 14),
          decoration: BoxDecoration(
            color: mine ? context.ink : context.surface,
            border: mine ? null : Border.all(color: context.line),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(
                widget.content,
                style: TextStyle(
                  color: mine ? context.canvas : context.ink,
                  height: 1.45,
                ),
                // T50 修复：① 选中文字后，在系统自带的复制/全选菜单里再加一个"引用"按钮，
                // 点了就把选中内容送回输入框（参照 opencode 的做法）。
                contextMenuBuilder: (menuContext, editableTextState) {
                  final selection = editableTextState.textEditingValue.selection;
                  final selected =
                      selection.textInside(editableTextState.textEditingValue.text);
                  final items = List<ContextMenuButtonItem>.of(
                    editableTextState.contextMenuButtonItems,
                  );
                  if (widget.onQuote != null && selected.trim().isNotEmpty) {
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
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () async {
                      await Clipboard.setData(
                          ClipboardData(text: widget.content));
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content: Text('已复制'), duration: Duration(seconds: 1)),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(Icons.copy_rounded,
                          size: 14,
                          color: mine
                              ? context.canvas.withValues(alpha: 0.7)
                              : context.subtle),
                    ),
                  ),
                ),
              ),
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
                                onPressed: () =>
                                    widget.onConfirmAction?.call(action, true),
                                child: const Text('确认执行'),
                              ),
                              const SizedBox(width: 8),
                              TextButton(
                                onPressed: () =>
                                    widget.onConfirmAction?.call(action, false),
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
              if (!mine && widget.evidence.isNotEmpty) ...[
                const SizedBox(height: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => setState(() => _expanded = !_expanded),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _expanded
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          size: 16,
                          color: context.subtle,
                        ),
                        const SizedBox(width: 3),
                        Flexible(
                          child: Text(
                            widget.evidence.map((e) => e.label).join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: context.subtle,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_expanded)
                  Container(
                    margin: const EdgeInsets.only(top: 6),
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: context.canvas,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: context.line),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final ev in widget.evidence)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: SelectableText(
                              '[${ev.label}] ${ev.detail}',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: context.subtle,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _WorkSessionsDialog extends StatefulWidget {
  const _WorkSessionsDialog({required this.sessions});
  final AnySessionStore sessions;

  @override
  State<_WorkSessionsDialog> createState() => _WorkSessionsDialogState();
}

class _WorkSessionsDialogState extends State<_WorkSessionsDialog> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _rename(AnySession s) async {
    final c = TextEditingController(text: s.title);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名对话'),
        content: TextField(controller: c, autofocus: true, maxLength: 40),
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
    final title = c.text.trim();
    c.dispose();
    if (ok == true && title.isNotEmpty) {
      await widget.sessions.renameSession(s.id, title);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = widget.sessions.searchWorkSessions(_search.text);
    return AlertDialog(
      title: const Text('工作对话'),
      content: SizedBox(
        width: 420,
        height: 360,
        child: Column(
          children: [
            TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search_rounded, size: 18),
                hintText: '搜索历史对话',
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: list.isEmpty
                  ? Center(
                      child: Text(
                        '暂无历史对话',
                        style: TextStyle(color: context.subtle),
                      ),
                    )
                  : ListView.builder(
                      itemCount: list.length,
                      itemBuilder: (_, i) {
                        final s = list[i];
                        return ListTile(
                          title: Text(
                            s.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            s.updatedAt.toLocal().toString().substring(0, 16),
                            style: const TextStyle(fontSize: 12),
                          ),
                          onTap: () => Navigator.pop(context, s.id),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: '重命名',
                                icon: const Icon(Icons.edit_outlined, size: 18),
                                onPressed: () => _rename(s),
                              ),
                              IconButton(
                                tooltip: '删除',
                                icon: const Icon(Icons.delete_outline_rounded,
                                    size: 18),
                                onPressed: () async {
                                  await widget.sessions.deleteSession(s.id);
                                  if (mounted) setState(() {});
                                },
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(context, '__new__'),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('新建对话'),
        ),
      ],
    );
  }
}