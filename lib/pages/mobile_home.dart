import 'dart:async';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../models/chat_models.dart';
import '../models/transfer_models.dart';
import '../services/app_state.dart';
import '../theme/app_theme.dart';
import 'devices_page.dart' show openChat;
import '../services/update_service.dart';
import 'settings_page.dart';
import 'mobile_library.dart';
import 'update_page.dart';
import 'vault_page.dart';

/// 手机主页（Grok 风格）：大号衬线问候 + 快速发送 + 设备会话列表。
/// 配对挪进了设置；底部不再有导航栏，设置在右上角。
class MobileHome extends StatefulWidget {
  const MobileHome({required this.appState, super.key});

  final AppState appState;

  @override
  State<MobileHome> createState() => _MobileHomeState();
}

class _MobileHomeState extends State<MobileHome> {
  AppState get appState => widget.appState;
  bool _updateShown = false;

  @override
  void initState() {
    super.initState();
    final from = updatedFromVersion;
    if (from != null) {
      updatedFromVersion = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已从 $from 更新到 $appVersion')));
      });
    }
    appState.onUpdateAvailable = (release) {
      if (_updateShown || !mounted) return;
      _updateShown = true;
      showDialog<bool>(
        context: context,
        builder: (_) => UpdateDialog(release: release, beforeInstall: widget.appState.flushPending),
      );
    };
  }

  @override
  void dispose() {
    appState.onUpdateAvailable = null;
    super.dispose();
  }

  String _greeting() {
    final h = DateTime.now().hour;
    if (h < 5) return '夜深了';
    if (h < 11) return '早上好';
    if (h < 14) return '中午好';
    if (h < 18) return '下午好';
    return '晚上好';
  }

  void _openSettings(BuildContext context) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(title: const Text('设置'), centerTitle: true),
        body: SettingsPage(appState: appState),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([appState, appState.chatStore]),
      builder: (context, _) {
        final devices = appState.devices;
        final online = devices.where((d) => d.online).toList();
        final name = appState.identityService.identity.name;
        return Scaffold(
          backgroundColor: context.canvas,
          body: SafeArea(
            child: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(22, 10, 8, 0),
                    child: Row(
                      children: [
                        const BrandMark(size: 30),
                        const SizedBox(width: 10),
                        Text('原传',
                            style: TextStyle(
                                fontFamily: context.titleFont,
                                fontSize: 20,
                                fontWeight: FontWeight.w600,
                                color: context.ink)),
                        const Spacer(),
                        MobileUpdateButton(beforeInstall: appState.flushPending),
                        IconButton(
                          tooltip: '收藏夹',
                          onPressed: () => Navigator.push(context, MaterialPageRoute<void>(
                            builder: (_) => MobileFavorites(appState.chatStore),
                          )),
                          icon: Icon(Icons.bookmark_border_rounded, color: context.ink),
                        ),
                        IconButton(
                          tooltip: '密码箱',
                          onPressed: () => Navigator.push(context, MaterialPageRoute<void>(
                            builder: (_) => VaultPage(controller: appState.vaultController),
                          )),
                          icon: Icon(Icons.lock_outline_rounded, color: context.ink),
                        ),
                        IconButton(
                          tooltip: '设置',
                          onPressed: () => _openSettings(context),
                          icon: Icon(Icons.tune_rounded, color: context.ink),
                        ),
                      ],
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Entrance(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 36, 24, 6),
                      child: Text(
                        '${_greeting()}，$name',
                        style: TextStyle(
                          fontFamily: context.titleFont,
                          fontSize: 30,
                          height: 1.25,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.4,
                          color: context.ink,
                        ),
                      ),
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 4, 24, 26),
                    child: Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: online.isNotEmpty
                                ? AppColors.success
                                : context.subtle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          devices.isEmpty
                              ? '还没有配对设备'
                              : online.isEmpty
                                  ? '设备都不在线，消息会在上线后送达'
                                  : '${online.map((d) => d.device.name).join('、')} 在线',
                          style:
                              TextStyle(fontSize: 13.5, color: context.subtle),
                        ),
                      ],
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: _QuickSend(
                      appState: appState,
                      target: online.isNotEmpty ? online.first : devices.firstOrNull),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 30, 24, 10),
                    child: Text('会话',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.6,
                            color: context.subtle)),
                  ),
                ),
                if (devices.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
                      child: Column(
                        children: [
                          Text('到设置里配对你的电脑，以后打开就会自动连接',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 13.5, color: context.subtle)),
                          const SizedBox(height: 16),
                          FilledButton.icon(
                            onPressed: () => _openSettings(context),
                            icon: const Icon(Icons.qr_code_scanner, size: 18),
                            label: const Text('去配对'),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  SliverList.builder(
                    itemCount: devices.length,
                    itemBuilder: (context, index) => Entrance(
                      delay: Duration(milliseconds: 50 * (index < 6 ? index : 6)),
                      child: _ConversationRow(
                          appState: appState, device: devices[index]),
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 40)),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 快速发送：三个大圆钮，直接发给在线的那台设备。
class _QuickSend extends StatelessWidget {
  const _QuickSend({required this.appState, required this.target});

  final AppState appState;
  final DiscoveredDevice? target;

  Future<void> _send(BuildContext context, bool images) async {
    final target = this.target;
    if (target == null) return;
    final items = images
        ? await appState.gateway.pickImages()
        : await appState.gateway.pickFiles();
    if (items.isEmpty) return;
    await appState.chatStore.sendFiles(target, items);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已发给 ${target.device.name}')));
    }
  }

  @override
  Widget build(BuildContext context) {

    Widget button(IconData icon, String label, VoidCallback onTap) => Pressable(
          scale: 0.94,
          onTap: onTap,
          child: Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            margin: const EdgeInsets.only(right: 10),
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: context.line),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18, color: context.ink),
                const SizedBox(width: 7),
                Text(label,
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: context.ink)),
              ],
            ),
          ),
        );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Wrap(
        runSpacing: 8,
        children: [
          if (target != null) button(Icons.photo_outlined, '照片',
              () => unawaited(_send(context, true))),
          if (target != null) button(Icons.insert_drive_file_outlined, '文件',
              () => unawaited(_send(context, false))),
          button(Icons.folder_open_rounded, '最新', () => Navigator.push(
            context, MaterialPageRoute<void>(
              builder: (_) => RecentDownloads(appState: appState, target: target),
            ),
          )),
        ],
      ),
    );
  }
}

class _ConversationRow extends StatelessWidget {
  const _ConversationRow({required this.appState, required this.device});

  final AppState appState;
  final DiscoveredDevice device;

  String _preview(ChatMessage? m) {
    if (m == null) return '还没有消息';
    return switch (m.kind) {
      ChatKind.text => (m.textContent ?? '').replaceAll('\n', ' '),
      ChatKind.image => '[图片]',
      ChatKind.file => '[文件] ${m.fileName ?? ''}',
    };
  }

  String _time(DateTime t) {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return '${two(t.hour)}:${two(t.minute)}';
    }
    return '${t.month}/${t.day}';
  }

  @override
  Widget build(BuildContext context) {
    final id = device.device.id;
    final messages = appState.chatStore.messagesOf(id);
    final last = messages.isEmpty ? null : messages.last;
    final unread = appState.chatStore.devicesWithUnread.contains(id);
    return InkWell(
      onTap: () => openChat(context, appState, id),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        child: Row(
          children: [
            SizedBox(
              width: 50,
              height: 50,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  DeviceAvatar(
                    size: 50,
                    icon: Icons.computer,
                    bytes: appState.deviceStore.avatarOf(id),
                  ),
                  Positioned(
                    right: -1,
                    bottom: -1,
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: device.online
                            ? AppColors.success
                            : const Color(0xFF8E8E93),
                        border: Border.all(color: context.canvas, width: 2.5),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(device.device.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontFamily: context.titleFont,
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                                color: context.ink)),
                      ),
                      if (last != null)
                        Text(_time(last.timestamp),
                            style: TextStyle(
                                fontSize: 12, color: context.subtle)),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(_preview(last),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 14, color: context.subtle)),
                      ),
                      if (unread)
                        Container(
                          width: 8,
                          height: 8,
                          margin: const EdgeInsets.only(left: 8),
                          decoration: BoxDecoration(
                              color: context.ink, shape: BoxShape.circle),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
