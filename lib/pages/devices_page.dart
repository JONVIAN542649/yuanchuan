import 'dart:async';
import 'dart:io';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/chat_models.dart';
import '../models/transfer_models.dart';
import '../services/app_state.dart';
import '../theme/app_theme.dart';
import '../theme/smooth_scroll.dart';
import 'cache_content_page.dart';
import 'chat_page.dart';
import 'scanner_page.dart';


/// 电脑端新界面复用：配对弹窗。
Future<void> showPairingDialog(BuildContext context, AppState appState) =>
    DevicesPage(appState: appState)._showPairingQr(context);

/// 手机新主页复用：打开和某台设备的聊天。
void openChat(BuildContext context, AppState appState, String deviceId) {
  appState.probeDevice(deviceId);
  Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => _ChatScreen(appState: appState, deviceId: deviceId),
  ));
}

/// 设置页复用：扫码配对（手机）。
Future<void> openScanner(BuildContext context, AppState appState) =>
    DevicesPage(appState: appState)._scan(context);

/// 电脑端新界面复用：防火墙提示横幅。
Widget firewallBanner(AppState appState) =>
    _FirewallBanner(appState: appState);

class DevicesPage extends StatelessWidget {
  const DevicesPage({required this.appState, super.key});

  final AppState appState;

  Future<void> _showPairingQr(BuildContext context) async {
    try {
      final initial = await appState.beginPairing();
      final changes = initial.watchAddresses();
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => StreamBuilder<PairingOffer>(
          stream: changes,
          initialData: initial,
          builder: (context, snapshot) => _pairingDialog(context, snapshot.data!),
        ),
      );
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  Widget _pairingDialog(BuildContext context, PairingOffer offer) => AlertDialog(
          title: const Text('配对新设备'),
          content: SizedBox(
            width: 340,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    color: Colors.white,
                    child: QrImageView(
                      data: offer.qrPayload,
                      size: 240,
                      backgroundColor: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                      appState.gateway.isAndroid
                          ? '电脑端“设备 → 显示配对码”，把 6 位设备码填进去即连。\n二维码和设备码 5 分钟内有效，配对只需一次。'
                          : '手机端“设备 → 扫码配对”，扫码即连。\n二维码和设备码 5 分钟内有效，配对只需一次。',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12, color: Colors.grey)),
                  if (!appState.gateway.isAndroid) ...[
                    _ReverseCodeEntry(appState: appState),
                  ],
                  const Divider(height: 28),
                  const Text('扫不了码？改用设备码配对',
                      style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Center(
                    child: SelectableText(
                      offer.deviceCode,
                      style: const TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 6),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text('手机端“扫码配对 → 手动输入设备码”，填入以下地址和上面的 6 位设备码：',
                      style: TextStyle(fontSize: 12, color: Colors.grey)),
                  const SizedBox(height: 8),
                  SelectableText(
                    '${offer.hosts.join(' 或 ')}，端口 ${offer.port}',
                    style: const TextStyle(fontSize: 13),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      final clipboard = StringBuffer()
                        ..writeln('设备码：${offer.deviceCode}')
                        ..writeln('地址：${offer.hosts.join(' 或 ')}')
                        ..writeln('端口：${offer.port}');
                      await Clipboard.setData(
                          ClipboardData(text: clipboard.toString()));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('配对信息已复制')));
                      }
                    },
                    icon: const Icon(Icons.copy, size: 16),
                    label: const Text('复制配对信息'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭')),
          ],
        );

  Future<void> _scan(BuildContext context) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ScannerPage(appState: appState),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final devices = appState.devices;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 840),
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  if (appState.showFirewallWarning)
                    _FirewallBanner(appState: appState),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final compact = constraints.maxWidth < 480;
                          final avatar = DeviceAvatar(
                            size: compact ? 44 : 52,
                            icon: appState.gateway.isAndroid
                                ? Icons.smartphone
                                : Icons.computer,
                            bytes: appState.selfAvatarBytes,
                          );
                          final details = Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  appState.identityService.identity.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontFamily: context.titleFont,
                                      fontSize: 18,
                                      fontWeight: FontWeight.w600,
                                      height: 1.25),
                                ),
                                const SizedBox(height: 3),
                                const Text(
                                  '局域网服务已启动 · 文件不经过云端',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 13,
                                      height: 1.4,
                                      color: Color(0xFF71767B)),
                                ),
                              ],
                            ),
                          );
                          final action = appState.gateway.isAndroid
                              ? Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    FilledButton.icon(
                                      style: FilledButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 16, vertical: 11),
                                        textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w600),
                                      ),
                                      onPressed: () => _scan(context),
                                      icon: const Icon(Icons.qr_code_scanner,
                                          size: 19),
                                      label: const Text('扫码配对'),
                                    ),
                                    // PairDrop 式双向：手机也能亮码，让电脑凭码配对。
                                    TextButton.icon(
                                      onPressed: () => _showPairingQr(context),
                                      icon: const Icon(Icons.qr_code, size: 17),
                                      label: const Text('本机显示配对码'),
                                    ),
                                  ],
                                )
                              : FilledButton.icon(
                                  style: FilledButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 16, vertical: 11),
                                    textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600),
                                  ),
                                  onPressed: () => _showPairingQr(context),
                                  icon: const Icon(Icons.qr_code, size: 19),
                                  label: const Text('显示配对码'),
                                );
                          if (compact) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    avatar,
                                    const SizedBox(width: 12),
                                    details,
                                  ],
                                ),
                                const SizedBox(height: 12),
                                Align(
                                    alignment: Alignment.centerRight,
                                    child: action),
                              ],
                            );
                          }
                          return Row(
                            children: [
                              avatar,
                              const SizedBox(width: 16),
                              details,
                              const SizedBox(width: 16),
                              action,
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text('信任设备',
                      style: TextStyle(
                          fontFamily: context.titleFont,
                          fontSize: 19,
                          fontWeight: FontWeight.w600,
                          color: context.ink)),
                  const SizedBox(height: 12),
                  if (devices.isEmpty)
                    const Card(
                      child: Padding(
                        padding:
                            EdgeInsets.symmetric(horizontal: 24, vertical: 44),
                        child: Column(
                          children: [
                            Icon(Icons.link_outlined,
                                size: 48, color: Color(0xFF8B98A5)),
                            SizedBox(height: 16),
                            Text('还没有配对设备',
                                style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: null)),
                            SizedBox(height: 8),
                            Text('电脑显示二维码，手机扫一次；以后打开应用就会自动连接。',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    fontSize: 12.5, color: Color(0xFF71767B))),
                          ],
                        ),
                      ),
                    )
                  else
                    ...devices.map((device) => Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child:
                              _DeviceCard(device: device, appState: appState),
                        )),
                ],
              ),
            ),
            _ChatComposer(appState: appState),
          ],
        ),
      ),
    );
  }
}

class _ChatComposer extends StatefulWidget {
  const _ChatComposer({required this.appState});

  final AppState appState;

  @override
  State<_ChatComposer> createState() => _ChatComposerState();
}

enum _AttachmentKind { image, file }

class _ChatComposerState extends State<_ChatComposer> {
  final _controller = TextEditingController();
  String? _targetId;

  @override
  void dispose() {
    _controller.dispose();
    _enterNode?.dispose();
    super.dispose();
  }

  DiscoveredDevice? _targetFor(List<DiscoveredDevice> devices) {
    if (devices.isEmpty) return null;
    for (final device in devices) {
      if (device.device.id == _targetId) return device;
    }
    for (final device in devices) {
      if (device.online) return device;
    }
    return devices.first;
  }

  FocusNode? _enterNode;

  Future<void> _sendText(DiscoveredDevice device) async {
    final text = _controller.text;
    if (text.isEmpty) return;
    _controller.clear();
    unawaited(widget.appState.sendText(device, text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已发送给 ${device.device.name}')),
      );
    }
  }

  Future<void> _openAttachments(DiscoveredDevice device) async {
    final kind = await showModalBottomSheet<_AttachmentKind>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined,
                  color: Color(0xFF536471)),
              title: const Text('图片'),
              subtitle: const Text('选择一张或多张照片，原图发送'),
              onTap: () => Navigator.pop(sheetContext, _AttachmentKind.image),
            ),
            ListTile(
              leading: const Icon(Icons.attach_file, color: Color(0xFF536471)),
              title: const Text('文件'),
              subtitle: const Text('选择手机或电脑中的文件'),
              onTap: () => Navigator.pop(sheetContext, _AttachmentKind.file),
            ),
          ],
        ),
      ),
    );
    if (kind == null) return;
    if (kind == _AttachmentKind.image) {
      await widget.appState.sendImages(device);
    } else {
      await widget.appState.sendFiles(device);
    }
  }

  @override
  Widget build(BuildContext context) {
    final devices = widget.appState.devices;
    final target = _targetFor(devices);
    if (target != null && _targetId != target.device.id) {
      _targetId = target.device.id;
    }
    return Container(
      color: Colors.transparent,
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: 4),
        child: Container(
          margin: const EdgeInsets.fromLTRB(14, 6, 14, 12),
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 8),
          decoration: BoxDecoration(
            color: context.surface,
            borderRadius: BorderRadius.circular(26),
            border: Border.all(color: context.line),
            boxShadow: [
              BoxShadow(
                color: Colors.black
                    .withValues(alpha: context.isDark ? 0.5 : 0.05),
                blurRadius: 30,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (devices.length > 1)
                Row(
                  children: [
                    const Text('发送给',
                        style:
                            TextStyle(fontSize: 12, color: Color(0xFF71767B))),
                    const SizedBox(width: 8),
                    DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: _targetId,
                        isDense: true,
                        style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF536471)),
                        items: [
                          for (final device in devices)
                            DropdownMenuItem(
                              value: device.device.id,
                              child: Text(
                                '${device.device.name}${device.online ? '' : '（离线）'}',
                              ),
                            ),
                        ],
                        onChanged: (id) => setState(() => _targetId = id),
                      ),
                    ),
                  ],
                ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      enabled: target != null,
                      minLines: 1,
                      maxLines: 4,
                      focusNode: _enterNode ??= FocusNode(onKeyEvent: (node, e) {
                        if (e is KeyDownEvent &&
                            (e.logicalKey == LogicalKeyboardKey.enter ||
                                e.logicalKey == LogicalKeyboardKey.numpadEnter) &&
                            !HardwareKeyboard.instance.isShiftPressed) {
                          final now = _targetFor(widget.appState.devices);
                          if (now != null &&
                              _controller.text.trim().isNotEmpty) {
                            _sendText(now);
                          }
                          return KeyEventResult.handled;
                        }
                        return KeyEventResult.ignored;
                      }),
                      textInputAction: TextInputAction.newline,
                      style: const TextStyle(fontSize: 14, height: 1.4),
                      decoration: InputDecoration(
                        isDense: true,
                        filled: false,
                        hintText: target == null
                            ? '先配对设备，再发送文字或文件'
                            : '发送给 ${target.device.name}…',
                        hintStyle: const TextStyle(
                            fontSize: 13, color: Color(0xFF8B98A5)),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 2, vertical: 11),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20),
                          borderSide: BorderSide.none,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20),
                          borderSide: BorderSide.none,
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20),
                          borderSide: BorderSide.none,
                        ),
                        disabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _RoundComposerButton(
                    tooltip: '添加文件或图片',
                    enabled: target != null,
                    background: context.chip,
                    foreground: context.ink,
                    glyph: '＋',
                    onPressed:
                        target == null ? null : () => _openAttachments(target),
                  ),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _controller,
                    builder: (context, value, _) {
                      if (value.text.isEmpty) return const SizedBox.shrink();
                      return Row(
                        children: [
                          const SizedBox(width: 6),
                          _RoundComposerButton(
                            tooltip: '发送文字',
                            enabled: target != null,
                            background: context.accentFill,
                            foreground: context.onAccent,
                            glyph: '↑',
                            onPressed:
                                target == null ? null : () => _sendText(target),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RoundComposerButton extends StatelessWidget {
  const _RoundComposerButton({
    required this.tooltip,
    required this.enabled,
    required this.background,
    required this.foreground,
    required this.glyph,
    required this.onPressed,
  });

  final String tooltip;
  final bool enabled;
  final Color background;
  final Color foreground;
  final String glyph;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: enabled ? background : context.chip,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: enabled ? onPressed : null,
          child: SizedBox(
            width: 42,
            height: 42,
            child: Center(
              child: Text(
                glyph,
                style: TextStyle(
                  fontSize: 23,
                  height: 1,
                  fontWeight: FontWeight.w500,
                  color: enabled ? foreground : const Color(0xFF8B98A5),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DeviceCard extends StatelessWidget {
  const _DeviceCard({required this.device, required this.appState});

  final DiscoveredDevice device;
  final AppState appState;

  IconData _deviceIcon() {
    final platform = appState.deviceStore.byId(device.device.id)?.platform ??
        device.device.platform;
    return switch (platform) {
      'android' || 'ios' => Icons.smartphone,
      'windows' || 'macos' || 'linux' => Icons.devices,
      // 旧配对记录没有平台字段：以本机平台反推对端，电脑对手机、手机对电脑。
      _ => appState.isDesktop ? Icons.smartphone : Icons.devices,
    };
  }

  @override
  Widget build(BuildContext context) {
    final online = device.online;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) =>
                _ChatScreen(appState: appState, deviceId: device.device.id),
          ));
        },
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            children: [
              Row(
                children: [
                  DeviceAvatar(
                    size: 44,
                    icon: _deviceIcon(),
                    bytes: appState.deviceStore.avatarOf(device.device.id),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          device.device.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              height: 1.3),
                        ),
                        const SizedBox(height: 2),
                        if (appState.deviceStore.remarkOf(device.device.id) !=
                            null)
                          Text(
                            appState.deviceStore
                                    .originalNameOf(device.device.id) ??
                                '',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 12, color: context.subtle),
                          ),
                        Text(
                          online ? '在线 · 可原样互传' : '离线 · 可选择文件，上线后自动传输',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 13,
                              height: 1.4,
                              // 一致性修复：在线/离线颜色别的地方用的是 AppColors.success/subtle，
                              // 这里之前写的是 Colors.green.shade700 和手敲的同款色值，统一掉。
                              color: online
                                  ? AppColors.success
                                  : AppColors.subtle),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: '更多',
                    icon: const Icon(Icons.more_horiz_rounded, size: 20),
                    onSelected: (value) async {
                      if (value == 'remark') {
                        final controller = TextEditingController(
                            text: appState.deviceStore
                                    .remarkOf(device.device.id) ??
                                '');
                        final remark = await showDialog<String>(
                          context: context,
                          builder: (dialogContext) => AlertDialog(
                            title: const Text('设置备注'),
                            content: TextField(
                              controller: controller,
                              autofocus: true,
                              decoration: InputDecoration(
                                hintText: appState.deviceStore
                                        .originalNameOf(device.device.id) ??
                                    '',
                                helperText: '只有你自己看得到；留空恢复显示对方的昵称',
                              ),
                              onSubmitted: (text) =>
                                  Navigator.pop(dialogContext, text),
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(dialogContext),
                                child: const Text('取消'),
                              ),
                              FilledButton(
                                onPressed: () => Navigator.pop(
                                    dialogContext, controller.text),
                                child: const Text('保存'),
                              ),
                            ],
                          ),
                        );
                        if (remark != null) {
                          await appState.setRemark(device.device.id, remark);
                        }
                        return;
                      }
                      if (value != 'remove') return;
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (dialogContext) => AlertDialog(
                          title: const Text('删除这台设备？'),
                          content: Text(
                              '删除「${device.device.name}」的配对记录。重装过应用的旧记录可以放心删除，之后需要重新配对才能互传。'),
                          actions: [
                            TextButton(
                              onPressed: () =>
                                  Navigator.pop(dialogContext, false),
                              child: const Text('取消'),
                            ),
                            FilledButton(
                              onPressed: () =>
                                  Navigator.pop(dialogContext, true),
                              child: const Text('删除'),
                            ),
                          ],
                        ),
                      );
                      if (confirmed == true) {
                        await appState.removeDevice(device.device.id);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'remark', child: Text('设置备注')),
                      PopupMenuItem(value: 'remove', child: Text('删除设备')),
                    ],
                  ),
                  TextButton.icon(
                    onPressed: () {
                      Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) => _ChatScreen(
                            appState: appState, deviceId: device.device.id),
                      ));
                    },
                    icon: const Icon(Icons.chat_bubble_outline, size: 16),
                    label: const Text('聊天', style: TextStyle(fontSize: 12.5)),
                  ),
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        // 一致性修复：同一文件里在线点一会用 AppColors.success 一会用
                        // Colors.green，统一成 AppColors。
                        color: online ? AppColors.success : AppColors.subtle),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 桌面端反向配对：对方（手机）显示 6 位设备码，填入即配对。
/// 局域网内自动尝试广播见过的地址；跨网自动走中继配对房间。
class _ReverseCodeEntry extends StatefulWidget {
  const _ReverseCodeEntry({required this.appState});

  final AppState appState;

  @override
  State<_ReverseCodeEntry> createState() => _ReverseCodeEntryState();
}

class _ReverseCodeEntryState extends State<_ReverseCodeEntry> {
  final controller = TextEditingController();
  bool pairing = false;
  String? error;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      pairing = true;
      error = null;
    });
    try {
      await widget.appState.pairByCodeOnly(controller.text);
      if (!mounted) return;
      // 该输入框就嵌在配对弹窗里，只需关掉这一层。
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('配对成功，以后启动会自动连接')));
    } catch (exception) {
      if (!mounted) return;
      setState(() {
        error = '$exception';
        pairing = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 28),
        const Text('对方显示配对码？直接输入它的 6 位设备码',
            style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          maxLength: 6,
          decoration: const InputDecoration(labelText: '对方的 6 位设备码'),
          onSubmitted: (_) {
            if (!pairing) _submit();
          },
        ),
        if (error != null) ...[
          const SizedBox(height: 8),
          Text(error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
        ],
        const SizedBox(height: 8),
        FilledButton.tonalIcon(
          onPressed: pairing ? null : _submit,
          icon: const Icon(Icons.key, size: 16),
          label: Text(pairing ? '正在配对…' : '凭设备码配对'),
        ),
      ],
    );
  }
}


/// 防火墙未放行入站端口时的提示横幅（手机 → 电脑单向不通的常见原因）。
class _FirewallBanner extends StatelessWidget {
  const _FirewallBanner({required this.appState});

  final AppState appState;

  @override
  Widget build(BuildContext context) {
    final status = appState.firewallStatus!;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        color: const Color(0x29FFA726),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.shield_outlined, color: Color(0xFFB26A00)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      status.message,
                      style: const TextStyle(fontSize: 13, height: 1.4),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: appState.dismissFirewallWarning,
                    child: const Text('忽略'),
                  ),
                  FilledButton.icon(
                    onPressed: appState.firewallFixing
                        ? null
                        : () async {
                            final ok = await appState.fixFirewall();
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                              content: Text(ok
                                  ? '已放行，手机现在可以向本机发送文件'
                                  : '未完成放行（可能在系统授权窗口点了“否”），可稍后重试'),
                            ));
                          },
                    icon: appState.firewallFixing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.build_outlined, size: 16),
                    label: const Text('一键放行（需管理员授权）'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}


/// 从设备卡片单独打开聊天时需要自己的 Scaffold：
/// 否则没有 Material 背景，整页发黑、文字带黄色双下划线。
class _ChatScreen extends StatelessWidget {
  const _ChatScreen({required this.appState, required this.deviceId});

  final AppState appState;
  final String deviceId;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: appState,
      builder: (context, _) {
        DiscoveredDevice? device;
        for (final item in appState.devices) {
          if (item.device.id == deviceId) device = item;
        }
        final route = appState.transferManager.lastConnectionLabel(deviceId);
        return Scaffold(
          appBar: AppBar(
            toolbarHeight: 48,
            centerTitle: true,
            title: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(device?.device.name ?? '聊天',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 16.5, fontWeight: FontWeight.w600)),
                ),
                if (route != null) ...[
                  const SizedBox(width: 6),
                  Text(route, style: TextStyle(fontSize: 11, color: context.subtle)),
                ],
                if (device != null) ...[
                  const SizedBox(width: 7),
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: device.online
                          ? AppColors.success
                          : const Color(0xFF8B98A5),
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              // T42/T44 修复：右上角原来固定放一个"远程操控"图标，现在改成"…"菜单
              // （查找聊天记录 / 缓存内容 / 设置当前聊天背景 / 清空聊天记录）；远程操控本身
              // 已经作为插件收进插件目录（plugin_registry.dart 的 remote 描述符），
              // 不再占用聊天页顶栏这个固定位置。
              _ChatMoreButton(appState: appState, deviceId: deviceId),
            ],
          ),
          body: AnimatedBuilder(
            animation: appState.chatStore,
            builder: (context, _) {
              final bg = appState.chatStore.backgroundOf(deviceId);
              final child = ChatPage(appState: appState, deviceId: deviceId);
              if (bg == null || !File(bg).existsSync()) return child;
              return Container(
                decoration: BoxDecoration(
                  image: DecorationImage(
                    image: FileImage(File(bg)),
                    fit: BoxFit.cover,
                  ),
                ),
                child: child,
              );
            },
          ),
        );
      },
    );
  }
}

/// T42 新功能：聊天页右上角"…"菜单——查找聊天记录 / 缓存内容 / 设置当前聊天背景 / 清空聊天记录。
class _ChatMoreButton extends StatelessWidget {
  const _ChatMoreButton({required this.appState, required this.deviceId});

  final AppState appState;
  final String deviceId;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: '更多',
      icon: const Icon(Icons.more_vert_rounded),
      onSelected: (value) => unawaited(_onSelected(context, value)),
      itemBuilder: (context) => const [
        PopupMenuItem(value: 'search', child: Text('查找聊天记录')),
        PopupMenuItem(value: 'cache', child: Text('缓存内容')),
        PopupMenuItem(value: 'background', child: Text('设置当前聊天背景')),
        PopupMenuItem(value: 'clear', child: Text('清空聊天记录')),
      ],
    );
  }

  Future<void> _onSelected(BuildContext context, String value) async {
    switch (value) {
      case 'search':
        await _showSearch(context);
      case 'cache':
        if (!context.mounted) return;
        await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) =>
              CacheContentPage(appState: appState, deviceId: deviceId),
        ));
      case 'background':
        await _pickBackground(context);
      case 'clear':
        await _confirmClear(context);
    }
  }

  Future<void> _showSearch(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => _ChatSearchDialog(
        messages: appState.chatStore.messagesOf(deviceId),
      ),
    );
  }

  Future<void> _pickBackground(BuildContext context) async {
    final current = appState.chatStore.backgroundOf(deviceId);
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('设置当前聊天背景'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialogContext, 'pick'),
            child: const Text('从本机选择一张图片'),
          ),
          if (current != null)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialogContext, 'reset'),
              child: const Text('恢复默认背景'),
            ),
        ],
      ),
    );
    if (choice == 'reset') {
      await appState.chatStore.setBackground(deviceId, null);
      return;
    }
    if (choice == 'pick') {
      final items = await appState.gateway.pickFiles();
      if (items.isEmpty) return;
      final path = items.first.path;
      if (path == null) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('这张图片没法直接取到本机路径，换一张试试')));
        }
        return;
      }
      await appState.chatStore.setBackground(deviceId, path);
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已设置聊天背景')));
      }
    }
  }

  Future<void> _confirmClear(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空这个聊天记录？'),
        content: const Text('只删除本机上的聊天记录，已收到的文件不会被删除。清空后无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialogContext).colorScheme.error),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok == true) {
      appState.chatStore.clearConversation(deviceId);
    }
  }
}

/// T42 新功能：聊天记录内查找——按文字/文件名过滤，点结果直接复制内容。
class _ChatSearchDialog extends StatefulWidget {
  const _ChatSearchDialog({required this.messages});

  final List<ChatMessage> messages;

  @override
  State<_ChatSearchDialog> createState() => _ChatSearchDialogState();
}

class _ChatSearchDialogState extends State<_ChatSearchDialog> {
  final _query = TextEditingController();
  final _scroll = SmoothScrollController();

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.text.trim().toLowerCase();
    final results = q.isEmpty
        ? const <ChatMessage>[]
        : widget.messages.where((m) {
            final text = (m.textContent ?? m.fileName ?? '').toLowerCase();
            return text.contains(q);
          }).toList();
    return AlertDialog(
      title: const Text('查找聊天记录'),
      content: SizedBox(
        width: 360,
        height: 420,
        child: Column(
          children: [
            TextField(
              controller: _query,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: '输入关键词',
                prefixIcon: Icon(Icons.search_rounded, size: 18),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: q.isEmpty
                  ? Center(
                      child: Text('输入关键词开始查找',
                          style: TextStyle(color: context.subtle)))
                  : results.isEmpty
                      ? Center(
                          child: Text('没有匹配的记录',
                              style: TextStyle(color: context.subtle)))
                      : ListView.builder(
                          controller: _scroll,
                          itemCount: results.length,
                          itemBuilder: (context, index) {
                            final m = results[index];
                            return ListTile(
                              dense: true,
                              title: Text(m.textContent ?? m.fileName ?? '',
                                  maxLines: 2, overflow: TextOverflow.ellipsis),
                              subtitle: Text(
                                  '${m.timestamp.month}月${m.timestamp.day}日 '
                                  '${m.timestamp.hour.toString().padLeft(2, '0')}:'
                                  '${m.timestamp.minute.toString().padLeft(2, '0')}'),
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
      ],
    );
  }
}
