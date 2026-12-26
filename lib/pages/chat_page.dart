import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/chat_models.dart';
import '../models/transfer_models.dart';
import '../services/app_state.dart';
import '../services/composite_clipboard.dart';
import '../services/speed_monitor.dart';
import '../services/window_presenter.dart';
import '../theme/app_theme.dart';
import 'image_viewer.dart';
import 'media_util.dart';
import '../theme/smooth_scroll.dart';

/// 聊天页：所有文字 / 图片 / 文件传输的统一入口。
/// 接收默认自动入库（配合设置里的"接收前询问"可改为手动确认）。
class ChatPage extends StatefulWidget {
  const ChatPage({required this.appState, this.deviceId, super.key});

  final AppState appState;

  /// 从设备卡片进入时指定会话；顶部不再显示设备切换条。
  final String? deviceId;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  String? _selectedDeviceId;
  final _inputController = TextEditingController();
  late final FocusNode _enterNode = FocusNode(onKeyEvent: (node, e) {
    if (e is KeyDownEvent &&
        (e.logicalKey == LogicalKeyboardKey.enter ||
            e.logicalKey == LogicalKeyboardKey.numpadEnter) &&
        !HardwareKeyboard.instance.isShiftPressed &&
        !Platform.isAndroid) {
      if (_inputController.text.trim().isNotEmpty) _sendText();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  });
  final _scrollController = SmoothScrollController();
  bool _sending = false;
  final Set<String> _selectedIds = {};

  bool get _selecting => _selectedIds.isNotEmpty;

  @override
  void initState() {
    super.initState();
    widget.appState.chatStore.addListener(_onStoreChanged);
    _selectDefaultDevice();
    // 列表是倒序的：一打开就停在最新消息，不用再一帧帧往下跳（以前会卡一下）。
  }

  @override
  void dispose() {
    widget.appState.chatStore.removeListener(_onStoreChanged);
    unawaited(widget.appState.draftStore.flush());
    _inputController.dispose();
    _enterNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  String get _draftKey =>
      _selectedDeviceId == null ? '' : 'peer:$_selectedDeviceId';

  void _restoreDraft() {
    final key = _draftKey;
    final text = key.isEmpty ? '' : widget.appState.draftStore.read(key);
    _inputController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  int _lastCount = -1;

  void _onStoreChanged() {
    if (!mounted) return;
    final id = _selectedDeviceId;
    final count =
        id == null ? 0 : widget.appState.chatStore.messagesOf(id).length;
    setState(() {});
    // 只在有新消息时滚到底，进度刷新不打断翻看历史。
    if (count != _lastCount) {
      _lastCount = count;
      _scrollToBottom();
    }
    _markOpenedLater();
  }

  /// 清红点放到下一帧：不能在通知回调或 build 里同步触发新的通知。
  void _markOpenedLater() {
    final id = _selectedDeviceId;
    if (id == null ||
        !widget.appState.chatStore.devicesWithUnread.contains(id)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.appState.chatStore.markOpened(id);
    });
  }

  void _selectDefaultDevice() {
    final devices = widget.appState.devices;
    _selectedDeviceId ??= widget.deviceId;
    if (_selectedDeviceId == null && devices.isNotEmpty) {
      // 优先选在线设备，其次第一台。
      final online = devices.where((device) => device.online);
      _selectedDeviceId =
          (online.isNotEmpty ? online.first : devices.first).device.id;
    }
    _restoreDraft();
    _markOpenedLater();
  }

  /// ListView.builder 的总高度是边排版边估算的，跳一次往往停在半路；
  /// 连续几帧跳到底，直到真正到底为止。
  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      if (_scrollController.offset < 1) return;
      unawaited(_scrollController.animateTo(0,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic));
    });
  }

  Future<void> _sendText() async {
    final text = _inputController.text.trim();
    if (text.isEmpty || _selectedDeviceId == null || _sending) return;
    final device = _deviceById(_selectedDeviceId!);
    if (device == null) return;
    setState(() => _sending = true);
    _inputController.clear();
    if (_draftKey.isNotEmpty) widget.appState.draftStore.clear(_draftKey);
    try {
      _scrollToBottom();
      await widget.appState.chatStore.sendText(device, text);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
      _scrollToBottom();
    }
  }

  Future<void> _pickAndSend({required bool images}) async {
    if (_selectedDeviceId == null) return;
    final device = _deviceById(_selectedDeviceId!);
    if (device == null) return;
    final gateway = widget.appState.gateway;
    final items =
        images ? await gateway.pickImages() : await gateway.pickFiles();
    if (items.isEmpty) return;
    _scrollToBottom();
    await widget.appState.chatStore.sendFiles(device, items);
  }

  bool _canCopy(ChatMessage message) => (message.textContent ?? '').isNotEmpty;

  Future<void> _copyMessage(ChatMessage message) async {
    try {
      await Clipboard.setData(ClipboardData(text: message.textContent!));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('已复制'), duration: Duration(seconds: 1)));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  void _startSelect(ChatMessage message) {
    HapticFeedback.mediumImpact();
    setState(() => _selectedIds.add(message.id));
  }

  void _toggleSelect(ChatMessage message) {
    setState(() {
      if (!_selectedIds.remove(message.id)) {
        _selectedIds.add(message.id);
      }
    });
  }

  Future<void> _copySelected(List<ChatMessage> messages) async {
    final picked = messages.where((m) => _selectedIds.contains(m.id)).toList();
    if (picked.isEmpty) return;
    final files = [
      for (final m in picked)
        if (m.kind != ChatKind.text) localPathOf(m),
    ].whereType<String>().toList();
    final texts = [
      for (final m in picked)
        if (m.kind == ChatKind.text) m.textContent ?? '',
    ];
    final hasText = texts.any((text) => text.trim().isNotEmpty);
    final hasMedia = picked.any((m) => m.kind != ChatKind.text);
    final targetDevice = _selectedDeviceId;
    if (!Platform.isWindows && targetDevice != null && hasText && hasMedia) {
      try {
        final segments = <ClipboardSegment>[];
        for (final m in picked) {
          if (m.kind == ChatKind.text) {
            final text = m.textContent ?? '';
            if (text.isNotEmpty) segments.add(ClipboardSegment.text(text));
            continue;
          }
          final name = m.fileName ?? '文件';
          final path = localPathOf(m);
          if (m.kind == ChatKind.image && path != null) {
            final file = File(path);
            if (file.existsSync() && file.lengthSync() <= 700 * 1024) {
              final mime = mimeForImagePath(name);
              segments.add(ClipboardSegment.image(
                dataUrl:
                    'data:$mime;base64,${base64Encode(file.readAsBytesSync())}',
                name: name,
                localPath: path,
              ));
              continue;
            }
          }
          segments.add(ClipboardSegment.file(name: name, path: path));
        }
        if (segments.isNotEmpty) {
          final message = await widget.appState.transferManager
              .sendCompositeClipboard(
                  targetDevice, [for (final s in segments) s.toJson()]);
          if (mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(message)));
            setState(_selectedIds.clear);
          }
          return;
        }
      } catch (_) {
        // 对端不可达或不支持时回退到手机本地纯文本复制。
      }
    }
    try {
      if (texts.isNotEmpty || !Platform.isWindows) {
        final buffer = StringBuffer();
        for (final m in picked) {
          if (buffer.isNotEmpty) buffer.writeln();
          buffer.write(m.kind == ChatKind.text
              ? (m.textContent ?? '')
              : '[${m.fileName ?? '文件'}]');
        }
        await Clipboard.setData(ClipboardData(text: buffer.toString()));
      } else if (files.isNotEmpty) {
        await WindowPresenter.copyFilesToClipboard(files);
        widget.appState.markFilesUsed(files);
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('已复制 ${picked.length} 条'),
            duration: const Duration(seconds: 2)));
        setState(_selectedIds.clear);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('复制失败：$error')));
      }
    }
  }

  Future<void> _saveSelected(List<ChatMessage> messages) async {
    final picked = messages
        .where((m) =>
            _selectedIds.contains(m.id) &&
            m.kind != ChatKind.text &&
            localPathOf(m) != null)
        .toList();
    if (picked.isEmpty) return;
    final failed = <String>{};
    final app = widget.appState;
    for (final m in picked) {
      try {
        if (await saveMessageToPhone(app, m) == null) failed.add(m.id);
      } catch (_) {
        failed.add(m.id);
      }
    }
    if (!mounted) return;
    final saved = picked.length - failed.length;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(failed.isEmpty
            ? '已保存 $saved 个文件到手机'
            : '已保存 $saved 个文件，${failed.length} 个失败，可重试')));
    setState(() => _selectedIds.retainAll(failed));
  }

  Future<void> _screenshot() async {
    final id = _selectedDeviceId;
    final device = id == null ? null : _deviceById(id);
    await widget.appState.captureAndSendScreenshot(device);
    _scrollToBottom();
  }

  DiscoveredDevice? _deviceById(String id) {
    for (final device in widget.appState.devices) {
      if (device.device.id == id) return device;
    }
    return null;
  }

  TransferRecord? _recordOf(ChatMessage message) {
    final transferId = message.transferId;
    if (transferId == null) return null;
    for (final record in widget.appState.transferManager.records) {
      if (record.id == transferId) return record;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.appState.chatStore;
    final devices = widget.appState.devices;
    _selectDefaultDevice();
    final selected = _selectedDeviceId;
    final messages =
        selected == null ? const <ChatMessage>[] : store.messagesOf(selected);
    final liveIds = {for (final m in messages) m.id};
    _selectedIds.removeWhere((id) => !liveIds.contains(id));
    final device = selected == null ? null : _deviceById(selected);
    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _selecting) {
          setState(_selectedIds.clear);
        }
      },
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: Column(
            children: [
              if (widget.deviceId == null) ...[
                _buildDeviceBar(devices, selected),
                Divider(height: 1, color: context.line),
              ],
              Expanded(
                child: messages.isEmpty
                    ? _buildEmptyState(device)
                    : ListView.builder(
                        controller: _scrollController,
                        reverse: true,
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                        itemCount: messages.length,
                        // 只建屏幕上看得见的几条，打开会话不再卡。
                        itemBuilder: (context, i) {
                          final index = messages.length - 1 - i;
                          return Entrance(
                            key: ValueKey(messages[index].id),
                            animate: DateTime.now()
                                    .difference(messages[index].timestamp)
                                    .inSeconds <
                                4,
                            child: Column(children: [
                              if (index == 0 ||
                                  messages[index]
                                          .timestamp
                                          .difference(
                                              messages[index - 1].timestamp)
                                          .inMinutes >=
                                      5)
                                Padding(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 10),
                                    child: Text(
                                        _timeLabel(messages[index].timestamp),
                                        style: TextStyle(
                                            fontSize: 12,
                                            color: context.subtle))),
                              _buildBubble(messages[index],
                                  deviceName: device?.device.name ?? '设备'),
                            ]),
                          );
                        },
                      ),
              ),
              Divider(height: 1, color: context.line),
              _selecting
                  ? _buildSelectionBar(messages)
                  : _buildComposer(selected != null && device != null),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDeviceBar(List<DiscoveredDevice> devices, String? selected) {
    final store = widget.appState.chatStore;
    return SizedBox(
      height: 52,
      child: devices.isEmpty
          // 修复：改用 context.subtle 之后这里不能再是 const（subtle 不是编译期常量）。
          ? Center(
              child: Text('还没有配对设备，先到"设备"页完成配对',
                  style: TextStyle(fontSize: 13, color: context.subtle)),
            )
          : ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              children: [
                for (final device in devices)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      selected: device.device.id == selected,
                      label: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(device.device.name),
                          if (store.devicesWithUnread
                              .contains(device.device.id))
                            const SizedBox(width: 6),
                          if (store.devicesWithUnread
                              .contains(device.device.id))
                            Container(
                              width: 8,
                              height: 8,
                              // 修复：换成主题的危险色，不再写死红色数值。
                              decoration: BoxDecoration(
                                color: context.danger,
                                shape: BoxShape.circle,
                              ),
                            ),
                        ],
                      ),
                      onSelected: (_) {
                        setState(() {
                          _selectedDeviceId = device.device.id;
                          _selectedIds.clear();
                        });
                        _restoreDraft();
                        _markOpenedLater();
                        _scrollToBottom();
                      },
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _buildEmptyState(DiscoveredDevice? device) {
    final name = device?.device.name;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            device?.online == true ? Icons.chat_bubble_outline : Icons.link_off,
            size: 52,
            color: context.subtle,
          ),
          const SizedBox(height: 14),
          Text(
            name == null ? '选择上方设备开始聊天' : '与 $name 的聊天',
            style: const TextStyle(
                fontSize: 15, fontWeight: FontWeight.w600, color: null),
          ),
          const SizedBox(height: 6),
          Text(
            device?.online == true
                ? '发文字、图片、文件都直接到对方聊天框，自动接收'
                : '设备暂时离线，发出的内容会在设备上线后自动续传',
            style: TextStyle(fontSize: 13, color: context.subtle),
          ),
        ],
      ),
    );
  }

  Widget _buildSelectionBar(List<ChatMessage> messages) {
    final picked = messages.where((m) => _selectedIds.contains(m.id)).toList();
    final allSelected =
        messages.isNotEmpty && _selectedIds.length == messages.length;
    final canCopy = picked.any((m) =>
        m.kind == ChatKind.text ||
        (Platform.isWindows && localPathOf(m) != null));
    final canSave = (Platform.isAndroid ||
            defaultTargetPlatform == TargetPlatform.android) &&
        picked.any((m) => m.kind != ChatKind.text && localPathOf(m) != null);
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
        color: context.surface,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('已选 ${_selectedIds.length} 条',
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: context.ink)),
            const SizedBox(width: 8),
            TextButton(
              onPressed: () {
                setState(() {
                  if (allSelected) {
                    _selectedIds.clear();
                  } else {
                    _selectedIds
                      ..clear()
                      ..addAll(messages.map((m) => m.id));
                  }
                });
              },
              child: Text(allSelected ? '取消全选' : '全选'),
            ),
            if (canSave)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: OutlinedButton.icon(
                  onPressed: () => unawaited(_saveSelected(messages)),
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: const Text('保存'),
                ),
              ),
            if (canCopy)
              FilledButton.icon(
                onPressed: () => unawaited(_copySelected(messages)),
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('复制'),
              ),
            IconButton(
              tooltip: '取消选择',
              onPressed: () => setState(_selectedIds.clear),
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildComposer(bool enabled) {
    final canSend = enabled && _inputController.text.trim().isNotEmpty;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: Container(
          padding: const EdgeInsets.fromLTRB(4, 4, 5, 4),
          decoration: BoxDecoration(
            color: context.surface,
            borderRadius: BorderRadius.circular(28),
            border: Border.all(color: context.line),
            boxShadow: [
              BoxShadow(
                color:
                    Colors.black.withValues(alpha: context.isDark ? 0.5 : 0.05),
                blurRadius: 30,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _ComposerIcon(
                icon: Icons.add_circle_outline_rounded,
                tooltip: '发文件',
                onTap: enabled ? () => _pickAndSend(images: false) : null,
              ),
              _ComposerIcon(
                icon: Icons.image_outlined,
                tooltip: '发图片',
                onTap: enabled ? () => _pickAndSend(images: true) : null,
              ),
              if (Platform.isWindows)
                _ComposerIcon(
                  icon: Icons.crop_rounded,
                  tooltip: '截图（${widget.appState.screenshotHotkeyLabel}）',
                  onTap: enabled ? () => unawaited(_screenshot()) : null,
                ),
              Expanded(
                child: TextField(
                  controller: _inputController,
                  enabled: enabled,
                  minLines: 1,
                  maxLines: 5,
                  focusNode: _enterNode,
                  // 手机：回车只换行，发送只靠右边的按钮。
                  textInputAction: Platform.isAndroid
                      ? TextInputAction.newline
                      : TextInputAction.send,
                  keyboardType: Platform.isAndroid
                      ? TextInputType.multiline
                      : TextInputType.text,
                  onSubmitted: Platform.isAndroid ? null : (_) => _sendText(),
                  onChanged: (value) {
                    if (_draftKey.isNotEmpty) {
                      widget.appState.draftStore.write(_draftKey, value);
                    }
                    setState(() {});
                  },
                  style: TextStyle(fontSize: 14.5, color: context.ink),
                  decoration: InputDecoration(
                    hintText: enabled ? '发消息…' : '选择设备后开始聊天',
                    filled: false,
                    isDense: true,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 13),
                  ),
                ),
              ),
              _SendButton(active: canSend, onTap: canSend ? _sendText : null),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBubble(ChatMessage message, {required String deviceName}) {
    final sending = message.direction == ChatDirection.send;
    final record = _recordOf(message);
    final rec = record;
    final statusLine = _statusLine(message, record);
    final speed = rec != null && message.active
        ? widget.appState.transferManager.speedOf(rec.id)
        : null;
    final eta = speed == null || rec == null
        ? null
        : formatEta(speed, rec.size - rec.bytesTransferred);
    final bubbleColor = sending ? context.bubbleSend : context.surface;
    final textColor = sending ? Colors.white : context.ink;
    final maxWidth = MediaQuery.of(context).size.width * 0.72;
    final note = message.note ?? '';
    final bubble = Container(
      padding: message.kind == ChatKind.image && canOpenMessage(message)
          ? const EdgeInsets.all(4)
          : const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
      constraints: BoxConstraints(maxWidth: maxWidth),
      decoration: BoxDecoration(
        color: bubbleColor,
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(20),
          topRight: const Radius.circular(20),
          bottomLeft: Radius.circular(sending ? 20 : 6),
          bottomRight: Radius.circular(sending ? 6 : 20),
        ),
        border: sending ? null : Border.all(color: context.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildContent(message, sending, textColor),
          if (statusLine != null) ...[
            const SizedBox(height: 4),
            Text(statusLine,
                style: TextStyle(
                    fontSize: 11.5,
                    color: message.status == ChatStatus.failed
                        ? Colors.red.shade400
                        : (sending ? Colors.white70 : context.subtle))),
          ],
          if (message.active &&
              record != null &&
              record.status == TransferStatus.transferring) ...[
            const SizedBox(height: 6),
            SizedBox(
              width: 180,
              child: LinearProgressIndicator(
                value: record.progress.clamp(0, 1),
                minHeight: 4,
                borderRadius: BorderRadius.circular(3),
                backgroundColor: sending ? Colors.white24 : context.line,
                valueColor: AlwaysStoppedAnimation(
                    sending ? Colors.white : context.ink),
              ),
            ),
            if (speed != null)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  '${formatBytes(speed)}/s${eta == null ? '' : ' · 剩余 $eta'}',
                  style: TextStyle(
                      fontSize: 10.5,
                      color: sending ? Colors.white70 : context.subtle),
                ),
              ),
          ],
        ],
      ),
    );
    // 气泡下面一行：时间 · 复制 · 备注（不挤在气泡里，文字也不再缩小）。
    final meta = Padding(
      padding: const EdgeInsets.only(top: 4, left: 4, right: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_canCopy(message))
            _metaButton(Icons.copy_rounded, '复制',
                () => unawaited(_copyMessage(message))),
          if (message.kind != ChatKind.text && localPathOf(message) != null)
            _metaButton(Icons.download_rounded, '下载',
                () => unawaited(_download(message))),
          _metaButton(
              Icons.bookmark_border_rounded,
              note.isEmpty ? '收藏' : '编辑收藏',
              () => note.isEmpty
                  ? widget.appState.chatStore.setNote(message.id, '已收藏')
                  : unawaited(_editNote(message)),
              active: note.isNotEmpty),
        ],
      ),
    );
    final selected = _selectedIds.contains(message.id);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: () => _startSelect(message),
      onTap: _selecting ? () => _toggleSelect(message) : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? context.ink.withValues(alpha: context.isDark ? 0.14 : 0.07)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (_selecting)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected ? context.accentFill : Colors.transparent,
                    border: Border.all(
                      color: selected ? context.accentFill : context.subtle,
                      width: 1.8,
                    ),
                  ),
                  child: selected
                      ? Icon(Icons.check_rounded,
                          size: 14, color: context.onAccent)
                      : null,
                ),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment:
                    sending ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Flexible(child: bubble),
                    ],
                  ),
                  if (note.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Container(
                        constraints: BoxConstraints(maxWidth: maxWidth),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: context.chip,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.bookmark_border_rounded,
                                size: 13, color: context.ink),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(note,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 12.5, color: context.ink)),
                            ),
                          ],
                        ),
                      ),
                    ),
                  IgnorePointer(ignoring: _selecting, child: meta),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _metaButton(IconData icon, String tooltip, VoidCallback onTap,
      {bool active = false}) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: SizedBox(
          width: 30,
          height: 48,
          child: Icon(icon,
              size: 16, color: active ? context.ink : context.subtle),
        ),
      ),
    );
  }

  Future<void> _editNote(ChatMessage message) async {
    final controller = TextEditingController(text: message.note ?? '');
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text((message.note ?? '').isEmpty ? '添加备注' : '修改备注'),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: 1,
          maxLines: 4,
          decoration: const InputDecoration(hintText: '写点什么，方便以后在收藏夹里找'),
        ),
        actions: [
          if ((message.note ?? '').isNotEmpty)
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, ''),
              child: const Text('删除备注'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (result == null) return;
    widget.appState.chatStore.setNote(message.id, result);
  }

  Future<void> _open(ChatMessage message) async {
    // 图片在应用里直接看，不再跳到相册 / 选择应用。
    if (message.kind == ChatKind.image) {
      await showImageViewer(context, widget.appState, message);
      return;
    }
    if (Platform.isAndroid) {
      final open = await showModalBottomSheet<bool>(
          context: context,
          showDragHandle: true,
          builder: (ctx) => SafeArea(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                ListTile(
                    title: Text(message.fileName ?? '文件'),
                    subtitle: Text('${message.size} B')),
                ListTile(
                    leading: const Icon(Icons.open_in_new),
                    title: const Text('打开文件'),
                    onTap: () => Navigator.pop(ctx, true)),
                ListTile(
                    leading: const Icon(Icons.download_rounded),
                    title: const Text('下载'),
                    onTap: () => Navigator.pop(ctx, false))
              ])));
      if (!mounted || open == null) return;
      if (!open) return _download(message);
    }
    final ok = await openMessageFile(context, message);
    if (ok) widget.appState.chatStore.markFileOpened(message.id);
  }

  Future<void> _download(ChatMessage message) async {
    try {
      final saved = await saveMessageToPhone(widget.appState, message);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(saved == null
              ? '这个文件本来就在手机里'
              : message.kind == ChatKind.image
                  ? '已保存到相册'
                  : '已保存到 下载/YuanChuan')));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$error')));
      }
    }
  }

  Widget _buildContent(ChatMessage message, bool sending, Color textColor) {
    switch (message.kind) {
      case ChatKind.text:
        final text = message.textContent ?? message.fileName ?? '';
        final style = TextStyle(fontSize: 15, height: 1.45, color: textColor);
        if (Platform.isAndroid ||
            Platform.isIOS ||
            defaultTargetPlatform == TargetPlatform.android ||
            _selecting) {
          return Text(text, style: style);
        }
        return SelectableText(text, style: style);
      case ChatKind.image:
      case ChatKind.file:
        final image = messageImage(message,
            maxWidth: 240,
            maxHeight: 220,
            radius: BorderRadius.circular(16),
            onError: () => _fileRow(message, textColor));
        final content = image ?? _fileRow(message, textColor);
        // 多选时移除内层点击识别器，整行统一切换勾选。
        if (_selecting) return content;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: (message.finalized ||
                      message.direction == ChatDirection.send) &&
                  canOpenMessage(message)
              ? () => unawaited(_open(message))
              : null,
          // 缩略图和文件行只负责绘制，长按始终由整行处理。
          child: IgnorePointer(child: content),
        );
    }
  }

  Widget _fileRow(ChatMessage message, Color textColor) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          message.kind == ChatKind.image
              ? Icons.image_outlined
              : Icons.insert_drive_file_outlined,
          size: 18,
          color: textColor,
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            message.fileName ?? '文件',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13.5, color: textColor),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          formatBytes(message.size),
          style: TextStyle(
              fontSize: 11,
              color: sendingSubtle(message.direction)
                  ? Colors.white70
                  : context.subtle),
        ),
      ],
    );
  }

  bool sendingSubtle(ChatDirection direction) =>
      direction == ChatDirection.send;

  String? _statusLine(ChatMessage message, TransferRecord? record) {
    if (message.status == ChatStatus.failed) {
      return record?.error ?? message.error ?? '发送失败';
    }
    return switch (message.status) {
      ChatStatus.pending => '等待发送',
      ChatStatus.transferring =>
        record?.status == TransferStatus.waiting ? '对方上线后送达' : '传输中…',
      // 常态不显示，界面更干净。
      ChatStatus.sent => null,
      ChatStatus.received => null,
      ChatStatus.failed => '发送失败',
      ChatStatus.cancelled => '已取消',
    };
  }

  String _timeLabel(DateTime time) {
    final now = DateTime.now();
    final sameDay =
        time.year == now.year && time.month == now.month && time.day == now.day;
    final hh = time.hour.toString().padLeft(2, '0');
    final mm = time.minute.toString().padLeft(2, '0');
    if (sameDay) return '$hh:$mm';
    return '${time.month}/${time.day} $hh:$mm';
  }
}

class _ComposerIcon extends StatelessWidget {
  const _ComposerIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Pressable(
        scale: 0.85,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Icon(icon,
              size: 22,
              color: onTap == null
                  ? context.subtle.withValues(alpha: 0.4)
                  : context.subtle),
        ),
      ),
    );
  }
}

/// 发送键：有内容时弹出渐变圆钮，没内容时缩小变灰。
class _SendButton extends StatelessWidget {
  const _SendButton({required this.active, required this.onTap});

  final bool active;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      scale: 0.86,
      onTap: onTap,
      child: AnimatedScale(
        scale: active ? 1 : 0.86,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutBack,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 260),
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: active ? context.accentFill : context.chip,
          ),
          child: Icon(Icons.arrow_upward_rounded,
              size: 22, color: active ? context.onAccent : context.subtle),
        ),
      ),
    );
  }
}
