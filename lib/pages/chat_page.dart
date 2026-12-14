import 'dart:async';
import 'dart:io';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/chat_models.dart';
import '../models/transfer_models.dart';
import '../services/app_state.dart';
import '../services/speed_monitor.dart';
import '../services/window_presenter.dart';
import '../theme/app_theme.dart';
import 'open_util.dart';

/// 聊天页：所有文字 / 图片 / 文件传输的统一入口。
/// 接收默认自动入库（配合设置里的"接收前询问"可改为手动确认）。
class ChatPage extends StatefulWidget {
  const ChatPage({required this.appState, super.key});

  final AppState appState;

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
        !HardwareKeyboard.instance.isShiftPressed) {
      if (_inputController.text.trim().isNotEmpty) _sendText();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  });
  final _scrollController = ScrollController();
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    widget.appState.chatStore.addListener(_onStoreChanged);
    _selectDefaultDevice();
    // 打开聊天就停在最新消息。
    _scrollToBottom();
  }

  @override
  void dispose() {
    widget.appState.chatStore.removeListener(_onStoreChanged);
    _inputController.dispose();
    _enterNode.dispose();
    _scrollController.dispose();
    super.dispose();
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
    if (_selectedDeviceId == null && devices.isNotEmpty) {
      // 优先选在线设备，其次第一台。
      final online = devices.where((device) => device.online);
      _selectedDeviceId =
          (online.isNotEmpty ? online.first : devices.first).device.id;
    }
    _markOpenedLater();
  }

  /// ListView.builder 的总高度是边排版边估算的，跳一次往往停在半路；
  /// 连续几帧跳到底，直到真正到底为止。
  void _scrollToBottom([int attempts = 6]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      position.jumpTo(position.maxScrollExtent);
      if (attempts > 1) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scrollController.hasClients) return;
          final p = _scrollController.position;
          if (p.pixels < p.maxScrollExtent - 1) _scrollToBottom(attempts - 1);
        });
      }
    });
  }

  Future<void> _sendText() async {
    final text = _inputController.text.trim();
    if (text.isEmpty || _selectedDeviceId == null || _sending) return;
    final device = _deviceById(_selectedDeviceId!);
    if (device == null) return;
    setState(() => _sending = true);
    _inputController.clear();
    try {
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
    await widget.appState.chatStore.sendFiles(device, items);
    _scrollToBottom();
  }

  bool _canCopy(ChatMessage message) {
    if (message.kind == ChatKind.text) {
      return (message.textContent ?? '').isNotEmpty;
    }
    // 文件放进剪贴板（CF_HDROP）目前只支持 Windows。
    return Platform.isWindows &&
        message.filePath != null &&
        File(message.filePath!).existsSync();
  }

  Future<void> _copyMessage(ChatMessage message) async {
    try {
      if (message.kind == ChatKind.text) {
        await Clipboard.setData(ClipboardData(text: message.textContent!));
      } else {
        await WindowPresenter.copyFilesToClipboard([message.filePath!]);
      }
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
    final device = selected == null ? null : _deviceById(selected);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: Column(
          children: [
            _buildDeviceBar(devices, selected),
            const Divider(height: 1, color: Color(0x29808080)),
            Expanded(
              child: messages.isEmpty
                  ? _buildEmptyState(device)
                  : ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                      itemCount: messages.length,
                      itemBuilder: (context, index) => Entrance(
                        // 只给刚到的消息播放进场动画，翻历史记录时不闪。
                        animate: DateTime.now()
                                .difference(messages[index].timestamp)
                                .inSeconds <
                            4,
                        child: _buildBubble(
                          messages[index],
                          deviceName: device?.device.name ?? '设备',
                        ),
                      ),
                    ),
            ),
            const Divider(height: 1, color: Color(0x29808080)),
            _buildComposer(selected != null && device != null),
          ],
        ),
      ),
    );
  }

  Widget _buildDeviceBar(List<DiscoveredDevice> devices, String? selected) {
    final store = widget.appState.chatStore;
    return SizedBox(
      height: 52,
      child: devices.isEmpty
          ? const Center(
              child: Text('还没有配对设备，先到"设备"页完成配对',
                  style: TextStyle(fontSize: 13, color: Color(0xFF71767B))),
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
                              decoration: const BoxDecoration(
                                color: Color(0xFFE53935),
                                shape: BoxShape.circle,
                              ),
                            ),
                        ],
                      ),
                      onSelected: (_) {
                        setState(() => _selectedDeviceId = device.device.id);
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
            color: const Color(0xFF8B98A5),
          ),
          const SizedBox(height: 14),
          Text(
            name == null ? '选择上方设备开始聊天' : '与 $name 的聊天',
            style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: null),
          ),
          const SizedBox(height: 6),
          Text(
            device?.online == true
                ? '发文字、图片、文件都直接到对方聊天框，自动接收'
                : '设备暂时离线，发出的内容会在设备上线后自动续传',
            style: const TextStyle(fontSize: 13, color: Color(0xFF71767B)),
          ),
        ],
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
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _sendText(),
                  onChanged: (_) => setState(() {}),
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
    final maxWidth = MediaQuery.of(context).size.width * 0.66;
    return Align(
      alignment: sending ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 5),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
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
          children: [
            if (message.source != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text('来自自动同步 · ${message.source}',
                    style: TextStyle(
                        fontSize: 10.5,
                        color: sending
                            ? Colors.white70
                            : const Color(0xFF8B98A5))),
              ),
            _buildContent(message, sending, textColor),
            if (statusLine != null) ...[
              const SizedBox(height: 4),
              Text(statusLine,
                  style: TextStyle(
                      fontSize: 11,
                      color: sending
                          ? Colors.white70
                          : (message.status == ChatStatus.failed
                              ? Colors.red.shade700
                              : const Color(0xFF71767B)))),
            ],
            if (message.active && record != null) ...[
              const SizedBox(height: 5),
              SizedBox(
                width: 180,
                child: LinearProgressIndicator(
                  value: record.progress.clamp(0, 1),
                  minHeight: 4,
                  borderRadius: BorderRadius.circular(3),
                  backgroundColor:
                      sending ? Colors.white24 : const Color(0x29808080),
                  valueColor: const AlwaysStoppedAnimation(Color(0xFF536471)),
                ),
              ),
              if (speed != null)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    '${formatBytes(speed)}/s${eta == null ? '' : ' · 剩余 $eta'}',
                    style: TextStyle(
                        fontSize: 10.5,
                        color:
                            sending ? Colors.white70 : const Color(0xFF71767B)),
                  ),
                ),
            ],
            const SizedBox(height: 3),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_timeLabel(message.timestamp),
                    style: TextStyle(
                        fontSize: 10,
                        color:
                            sending ? Colors.white60 : const Color(0xFF8B98A5))),
                if (_canCopy(message)) ...[
                  const SizedBox(width: 8),
                  Tooltip(
                    message: '复制',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(4),
                      onTap: () => unawaited(_copyMessage(message)),
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(Icons.copy_rounded,
                            size: 14,
                            color: sending
                                ? Colors.white70
                                : const Color(0xFF8B98A5)),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(ChatMessage message, bool sending, Color textColor) {
    switch (message.kind) {
      case ChatKind.text:
        final text = message.textContent ?? message.fileName ?? '';
        return SelectableText(
          text,
          style: TextStyle(fontSize: 14, height: 1.4, color: textColor),
        );
      case ChatKind.image:
        final path = message.filePath;
        Widget content;
        if (path != null && File(path).existsSync()) {
          content = ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220, maxHeight: 180),
              child: Image.file(
                File(path),
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => _fileRow(message, textColor),
              ),
            ),
          );
        } else {
          content = _fileRow(message, textColor);
        }
        if (message.finalized) {
          content = GestureDetector(
            onTap: path == null
                ? null
                : () => unawaited(openLocalFile(context, path)),
            child: content,
          );
        }
        return content;
      case ChatKind.file:
        return GestureDetector(
          onTap: message.finalized && message.filePath != null
              ? () => unawaited(openLocalFile(context, message.filePath!))
              : null,
          child: _fileRow(message, textColor),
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
                  : const Color(0xFF71767B)),
        ),
      ],
    );
  }

  bool sendingSubtle(ChatDirection direction) =>
      direction == ChatDirection.send;

  String? _statusLine(ChatMessage message, TransferRecord? record) {
    if (record != null && record.error != null) return record.error;
    if (message.error != null) return message.error;
    return switch (message.status) {
      ChatStatus.pending => '等待发送',
      ChatStatus.transferring => '传输中…',
      ChatStatus.sent => '已发送',
      ChatStatus.received => '已自动接收',
      ChatStatus.failed => '失败，可从设备页重发',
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
