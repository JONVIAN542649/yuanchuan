import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../theme/app_theme.dart';
import '../vault/password_policy.dart';
import '../vault/recovery_key.dart';
import '../vault/totp.dart';
import '../vault/vault_controller.dart';
import '../vault/vault_engine.dart';

class VaultPage extends StatefulWidget {
  const VaultPage({
    required this.controller,
    this.embedded = false,
    super.key,
  });

  final VaultController controller;
  final bool embedded;

  @override
  State<VaultPage> createState() => _VaultPageState();
}

class _VaultPageState extends State<VaultPage> with WidgetsBindingObserver {
  VaultController get c => widget.controller;

  final _searchCtrl = TextEditingController();
  final _createPwdCtrl = TextEditingController();
  final _createConfirmCtrl = TextEditingController();
  final _unlockCtrl = TextEditingController();

  bool _createObscure = true;
  bool _unlockObscure = true;
  bool _unlockUseRecovery = false;

  String? _selectedEntryId;
  VaultEntrySecret? _activeSecret;
  bool _revealPassword = false;
  bool _revealNotes = false;
  Timer? _totpTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    c.addListener(_onControllerChanged);
    unawaited(c.initialize());
    unawaited(c.setCaptureProtected(true));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    c.removeListener(_onControllerChanged);
    _totpTimer?.cancel();
    _searchCtrl.dispose();
    _createPwdCtrl.dispose();
    _createConfirmCtrl.dispose();
    _unlockCtrl.dispose();
    unawaited(c.setCaptureProtected(false));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(c.lock());
    }
  }

  void _onControllerChanged() {
    if (!c.isUnlocked) {
      _selectedEntryId = null;
      _activeSecret = null;
      _revealPassword = false;
      _revealNotes = false;
      _totpTimer?.cancel();
      _totpTimer = null;
    } else if (_selectedEntryId != null &&
        !c.entries.any((e) => e.entryId == _selectedEntryId)) {
      _selectedEntryId = null;
      _activeSecret = null;
    }
    if (mounted) setState(() {});
  }

  void _selectEntry(String entryId) {
    try {
      final secret = c.readSecret(entryId);
      setState(() {
        _selectedEntryId = entryId;
        _activeSecret = secret;
        _revealPassword = false;
        _revealNotes = false;
      });
      _totpTimer?.cancel();
      if (secret.totpSecret.trim().isNotEmpty) {
        _totpTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (mounted) setState(() {});
        });
      }
    } catch (e) {
      _toast('读取条目失败：$e');
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 3)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = Listener(
      onPointerDown: (_) => c.touchActivity(),
      child: AnimatedBuilder(
        animation: c,
        builder: (context, _) {
          if (!c.initialized) {
            return const Center(child: CircularProgressIndicator());
          }
          if (c.errorMessage != null && !c.hasVault && !c.keystoreLost) {
            return _buildErrorState(context);
          }
          if (!c.hasVault && !c.keystoreLost) {
            return _buildOnboarding(context);
          }
          if (!c.isUnlocked) {
            return _buildLocked(context);
          }
          return _buildUnlocked(context);
        },
      ),
    );

    if (widget.embedded) {
      return Container(color: context.canvas, child: body);
    }
    return Scaffold(
      backgroundColor: context.canvas,
      appBar: AppBar(
        title: const Text('密码保险箱'),
        centerTitle: true,
        actions: [
          if (c.isUnlocked)
            IconButton(
              tooltip: '锁定',
              onPressed: () => unawaited(c.lock()),
              icon: const Icon(Icons.lock_outline_rounded),
            ),
        ],
      ),
      body: SafeArea(child: body),
    );
  }

  Widget _buildErrorState(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded,
                size: 42, color: Colors.red.shade400),
            const SizedBox(height: 12),
            Text('密码箱初始化失败',
                style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: context.ink)),
            const SizedBox(height: 8),
            Text(c.errorMessage ?? '',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: context.subtle)),
          ],
        ),
      ),
    );
  }

  Widget _buildOnboarding(BuildContext context) {
    final pwd = _createPwdCtrl.text;
    final entropy =
        pwd.isEmpty ? 0.0 : PasswordPolicy.estimateEntropyBits(pwd);
    final progress = (entropy / 80.0).clamp(0.0, 1.0);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: context.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.lock_outline_rounded,
                        size: 26, color: context.ink),
                    const SizedBox(width: 10),
                    Text('创建本地密码保险箱',
                        style: TextStyle(
                            fontFamily: context.titleFont,
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                            color: context.ink)),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  '零云端、零账号，所有密码经 Argon2id + XChaCha20-Poly1305 本地加密保存。主密码与恢复密钥请务必离线抄写备份。',
                  style: TextStyle(fontSize: 13, color: context.subtle),
                ),
                const SizedBox(height: 18),
                TextField(
                  controller: _createPwdCtrl,
                  obscureText: _createObscure,
                  enableSuggestions: false,
                  autocorrect: false,
                  enableIMEPersonalizedLearning: false,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: '主密码（至少 12 位，建议口令短语）',
                    suffixIcon: IconButton(
                      onPressed: () =>
                          setState(() => _createObscure = !_createObscure),
                      icon: Icon(_createObscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 5,
                        borderRadius: BorderRadius.circular(4),
                        backgroundColor: context.chip,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text('${entropy.toStringAsFixed(0)} bit',
                        style: TextStyle(fontSize: 12, color: context.subtle)),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _createConfirmCtrl,
                  obscureText: _createObscure,
                  enableSuggestions: false,
                  autocorrect: false,
                  enableIMEPersonalizedLearning: false,
                  decoration: const InputDecoration(labelText: '确认主密码'),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: c.busy
                        ? null
                        : () {
                            final phrase = c.generatePassphrase();
                            setState(() {
                              _createPwdCtrl.text = phrase;
                              _createConfirmCtrl.text = phrase;
                              _createObscure = false;
                            });
                          },
                    icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                    label: const Text('生成 5 词 Diceware 口令短语'),
                  ),
                ),
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: c.busy ? null : _handleCreateVault,
                  child: c.busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('创建保险箱'),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: c.busy ? null : _handleColdImportDialog,
                  icon: const Icon(Icons.restore_rounded, size: 18),
                  label: const Text('从 .ycvault 备份恢复'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _handleCreateVault() async {
    final pwd = _createPwdCtrl.text;
    final confirm = _createConfirmCtrl.text;
    if (pwd != confirm) {
      _toast('两次输入的主密码不一致');
      return;
    }
    try {
      final recoveryKey32 = await c.createVault(pwd);
      _createPwdCtrl.clear();
      _createConfirmCtrl.clear();
      if (!mounted) return;
      await _showRecoveryKeyDialog(recoveryKey32);
    } catch (e) {
      _toast('$e');
    }
  }

  Widget _buildLocked(BuildContext context) {
    final wm = c.watermarkStatus;
    final blockedRollback = wm == WatermarkStatus.rollbackDetected;
    final unverifiable = wm == WatermarkStatus.unverifiable || c.keystoreLost;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: context.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: context.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      blockedRollback
                          ? Icons.gpp_bad_rounded
                          : Icons.lock_rounded,
                      size: 26,
                      color: blockedRollback
                          ? Colors.red.shade400
                          : context.ink,
                    ),
                    const SizedBox(width: 10),
                    Text('密码保险箱已锁定',
                        style: TextStyle(
                            fontFamily: context.titleFont,
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                            color: context.ink)),
                  ],
                ),
                if (blockedRollback) ...[
                  const SizedBox(height: 14),
                  _alertBanner(
                    color: Colors.red.shade400,
                    title: '检测到高水位回滚或篡改，已阻止常规解锁',
                    body: c.watermarkReason ?? '本地库版本低于设备历史记录。请核对后通过 .ycvault 冷恢复重新锚定。',
                    actions: [
                      FilledButton(
                        onPressed: c.busy ? null : _handleColdImportDialog,
                        child: const Text('从 .ycvault 冷恢复'),
                      ),
                    ],
                  ),
                ] else if (unverifiable) ...[
                  const SizedBox(height: 14),
                  _alertBanner(
                    color: Colors.amber.shade700,
                    title: c.keystoreLost ? '本机硬件密钥已重置' : '本机高水位状态不可校验',
                    body: c.watermarkReason ?? '若您刚重置过系统登录密码或 Keystore，可重新锚定或冷恢复。',
                    actions: [
                      if (!c.keystoreLost)
                        OutlinedButton(
                          onPressed: c.busy ? null : _handleReanchorWatermark,
                          child: const Text('重新锚定水位'),
                        ),
                      FilledButton(
                        onPressed: c.busy ? null : _handleColdImportDialog,
                        child: const Text('从 .ycvault 冷恢复'),
                      ),
                    ],
                  ),
                ],
                if (!blockedRollback) ...[
                  const SizedBox(height: 16),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: false, label: Text('主密码解锁')),
                      ButtonSegment(value: true, label: Text('恢复密钥解锁')),
                    ],
                    selected: {_unlockUseRecovery},
                    onSelectionChanged: (v) {
                      setState(() {
                        _unlockUseRecovery = v.first;
                        _unlockCtrl.clear();
                      });
                    },
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _unlockCtrl,
                    obscureText: !_unlockUseRecovery && _unlockObscure,
                    maxLines: _unlockUseRecovery ? 3 : 1,
                    enableSuggestions: false,
                    autocorrect: false,
                    enableIMEPersonalizedLearning: false,
                    onSubmitted: (_) => unawaited(_handleUnlock()),
                    decoration: InputDecoration(
                      labelText: _unlockUseRecovery
                          ? '输入 Crockford Base32 或 24 词 BIP-39 恢复密钥'
                          : '主密码',
                      suffixIcon: _unlockUseRecovery
                          ? null
                          : IconButton(
                              onPressed: () => setState(
                                  () => _unlockObscure = !_unlockObscure),
                              icon: Icon(_unlockObscure
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined),
                            ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: c.busy ? null : _handleUnlock,
                    child: c.busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('解锁'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _alertBanner({
    required Color color,
    required String title,
    required String body,
    required List<Widget> actions,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: TextStyle(
                  fontSize: 13.5, fontWeight: FontWeight.w600, color: color)),
          const SizedBox(height: 6),
          Text(body, style: TextStyle(fontSize: 12.5, color: context.ink)),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: actions),
        ],
      ),
    );
  }

  Future<void> _handleUnlock() async {
    final raw = _unlockCtrl.text;
    if (raw.isEmpty) {
      _toast('请输入解锁凭据');
      return;
    }
    try {
      if (_unlockUseRecovery) {
        await c.unlockWithRecoveryKey(raw);
      } else {
        await c.unlockWithPassword(raw);
      }
      _unlockCtrl.clear();
    } catch (e) {
      _toast('$e');
    }
  }

  Future<void> _handleReanchorWatermark() async {
    final pwd = _unlockCtrl.text;
    if (pwd.isEmpty) {
      _toast('请先在下方输入主密码，再点击重新锚定');
      return;
    }
    try {
      await c.reanchorWatermark(pwd);
      _toast('水位已重新锚定');
    } catch (e) {
      _toast('$e');
    }
  }

  Widget _buildUnlocked(BuildContext context) {
    final q = _searchCtrl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? c.entries
        : c.entries
            .where((e) =>
                e.title.toLowerCase().contains(q) ||
                e.domain.toLowerCase().contains(q) ||
                e.username.toLowerCase().contains(q) ||
                e.tags.any((t) => t.toLowerCase().contains(q)))
            .toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  enableSuggestions: false,
                  autocorrect: false,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: '搜索标题、域名、账号或标签…',
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    isDense: true,
                    suffixIcon: _searchCtrl.text.isNotEmpty
                        ? IconButton(
                            onPressed: () =>
                                setState(() => _searchCtrl.clear()),
                            icon: const Icon(Icons.close_rounded, size: 18),
                          )
                        : null,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: () => unawaited(_openEntryEditor()),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('新建'),
              ),
              const SizedBox(width: 6),
              IconButton(
                tooltip: '安全与备份',
                onPressed: () => unawaited(_openSecurityDialog()),
                icon: const Icon(Icons.shield_outlined),
              ),
              if (widget.embedded)
                IconButton(
                  tooltip: '锁定',
                  onPressed: () => unawaited(c.lock()),
                  icon: const Icon(Icons.lock_outline_rounded),
                ),
            ],
          ),
        ),
        if (c.clipboardSecondsLeft > 0)
          Container(
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: context.chip,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Icon(Icons.timer_outlined, size: 16, color: context.ink),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '已安全复制，${c.clipboardSecondsLeft} 秒后自动清空剪贴板',
                    style: TextStyle(fontSize: 12.5, color: context.ink),
                  ),
                ),
                TextButton(
                  onPressed: () => unawaited(c.clearClipboard()),
                  child: const Text('立即清空'),
                ),
              ],
            ),
          ),
        const Divider(height: 1),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 720;
              if (wide) {
                return Row(
                  children: [
                    SizedBox(
                      width: 300,
                      child: _buildEntryList(filtered),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(child: _buildDetailOrPlaceholder()),
                  ],
                );
              }
              if (_selectedEntryId != null && _activeSecret != null) {
                return Column(
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => setState(() {
                          _selectedEntryId = null;
                          _activeSecret = null;
                        }),
                        icon: const Icon(Icons.arrow_back_rounded, size: 18),
                        label: const Text('返回列表'),
                      ),
                    ),
                    Expanded(child: _buildDetailOrPlaceholder()),
                  ],
                );
              }
              return _buildEntryList(filtered);
            },
          ),
        ),
      ],
    );
  }

  Widget _buildEntryList(List<VaultEntryIndex> list) {
    if (list.isEmpty) {
      return Center(
        child: Text(
          c.entries.isEmpty ? '还没有密码条目，点右上角“新建”添加' : '没有匹配的条目',
          style: TextStyle(fontSize: 13.5, color: context.subtle),
        ),
      );
    }
    return ListView.separated(
      itemCount: list.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final item = list[i];
        final selected = item.entryId == _selectedEntryId;
        return ListTile(
          selected: selected,
          selectedTileColor: context.chip,
          leading: CircleAvatar(
            backgroundColor: context.chip,
            foregroundColor: context.ink,
            child: Text(
              item.title.isEmpty ? '?' : item.title.characters.first.toUpperCase(),
            ),
          ),
          title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            [if (item.username.isNotEmpty) item.username, item.domain]
                .where((s) => s.isNotEmpty)
                .join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => _selectEntry(item.entryId),
        );
      },
    );
  }

  Widget _buildDetailOrPlaceholder() {
    final id = _selectedEntryId;
    final secret = _activeSecret;
    if (id == null || secret == null) {
      return Center(
        child: Text('选择左侧条目以按需解密查看',
            style: TextStyle(fontSize: 13.5, color: context.subtle)),
      );
    }
    final idx = c.entries.firstWhere((e) => e.entryId == id);
    TotpCode? totp;
    String? totpErr;
    if (secret.totpSecret.trim().isNotEmpty) {
      try {
        totp = Totp.generate(secret.totpSecret);
      } catch (e) {
        totpErr = '$e';
      }
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(idx.title,
                    style: TextStyle(
                        fontFamily: context.titleFont,
                        fontSize: 22,
                        fontWeight: FontWeight.w600,
                        color: context.ink)),
              ),
              OutlinedButton.icon(
                onPressed: () => unawaited(_openEntryEditor(index: idx, secret: secret)),
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: const Text('编辑'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () => unawaited(_confirmDelete(idx)),
                icon: Icon(Icons.delete_outline_rounded,
                    size: 16, color: Colors.red.shade400),
                label: Text('删除', style: TextStyle(color: Colors.red.shade400)),
              ),
            ],
          ),
          if (idx.domain.isNotEmpty || idx.url.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              idx.url.isNotEmpty ? idx.url : idx.domain,
              style: TextStyle(fontSize: 13, color: context.subtle),
            ),
          ],
          const SizedBox(height: 18),
          if (idx.username.isNotEmpty)
            _detailField(
              label: '账号 / 用户名',
              value: idx.username,
              onCopy: () => unawaited(c.copySecret(idx.username)),
            ),
          _detailField(
            label: '密码',
            value: _revealPassword ? secret.password : '••••••••••••••••',
            trailing: [
              IconButton(
                tooltip: _revealPassword ? '隐藏' : '显示',
                onPressed: () =>
                    setState(() => _revealPassword = !_revealPassword),
                icon: Icon(_revealPassword
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined),
              ),
              IconButton(
                tooltip: '安全复制（30 秒后清空）',
                onPressed: () => unawaited(c.copySecret(secret.password)),
                icon: const Icon(Icons.copy_rounded),
              ),
            ],
          ),
          if (totp != null || totpErr != null)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: context.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: context.line),
              ),
              child: totp != null
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('动态口令 (TOTP)',
                            style:
                                TextStyle(fontSize: 12, color: context.subtle)),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Text(
                              '${totp.code.substring(0, 3)} ${totp.code.substring(3)}',
                              style: TextStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 2,
                                  color: context.ink),
                            ),
                            const Spacer(),
                            Text('${totp.secondsRemaining}s',
                                style: TextStyle(
                                    fontSize: 12.5, color: context.subtle)),
                            const SizedBox(width: 8),
                            IconButton(
                              tooltip: '复制动态口令',
                              onPressed: () =>
                                  unawaited(c.copySecret(totp!.code)),
                              icon: const Icon(Icons.copy_rounded),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        LinearProgressIndicator(
                          value: totp.secondsRemaining / totp.period,
                          minHeight: 4,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ],
                    )
                  : Text('TOTP 密钥无效：$totpErr',
                      style: TextStyle(color: Colors.red.shade400)),
            ),
          if (secret.notes.isNotEmpty)
            _detailField(
              label: '备注',
              value: _revealNotes ? secret.notes : '••••••（点击右侧眼睛查看）',
              trailing: [
                IconButton(
                  tooltip: _revealNotes ? '隐藏' : '显示',
                  onPressed: () => setState(() => _revealNotes = !_revealNotes),
                  icon: Icon(_revealNotes
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined),
                ),
              ],
            ),
          if (idx.tags.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tag in idx.tags) Chip(label: Text(tag)),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _detailField({
    required String label,
    required String value,
    VoidCallback? onCopy,
    List<Widget>? trailing,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: context.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.line),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: TextStyle(fontSize: 12, color: context.subtle)),
                const SizedBox(height: 4),
                Text(value,
                    style: TextStyle(fontSize: 15, color: context.ink)),
              ],
            ),
          ),
          if (onCopy != null)
            IconButton(
              tooltip: '复制',
              onPressed: onCopy,
              icon: const Icon(Icons.copy_rounded),
            ),
          if (trailing != null) ...trailing,
        ],
      ),
    );
  }

  Future<void> _confirmDelete(VaultEntryIndex idx) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dc) => AlertDialog(
        title: const Text('删除条目'),
        content: Text('确定删除「${idx.title}」吗？删除后将生成加密墓碑并擦除载荷。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dc, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(dc, true),
              child: const Text('删除')),
        ],
      ),
    );
    if (ok == true) {
      c.deleteEntry(idx.entryId);
    }
  }

  Future<void> _openEntryEditor({
    VaultEntryIndex? index,
    VaultEntrySecret? secret,
  }) async {
    final titleCtrl = TextEditingController(text: index?.title ?? '');
    final userCtrl = TextEditingController(text: index?.username ?? '');
    final pwdCtrl = TextEditingController(text: secret?.password ?? '');
    final domainCtrl = TextEditingController(text: index?.domain ?? '');
    final urlCtrl = TextEditingController(text: index?.url ?? '');
    final totpCtrl = TextEditingController(text: secret?.totpSecret ?? '');
    final tagsCtrl = TextEditingController(text: index?.tags.join(', ') ?? '');
    final notesCtrl = TextEditingController(text: secret?.notes ?? '');
    var obscure = true;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dc) => _DialogScope(
        controllers: [
          titleCtrl,
          userCtrl,
          pwdCtrl,
          domainCtrl,
          urlCtrl,
          totpCtrl,
          tagsCtrl,
          notesCtrl,
        ],
        child: StatefulBuilder(
          builder: (dc, setModal) => AlertDialog(
          title: Text(index == null ? '新建密码条目' : '编辑条目'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: titleCtrl,
                    enableSuggestions: false,
                    autocorrect: false,
                    decoration: const InputDecoration(labelText: '标题 *'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: userCtrl,
                    enableSuggestions: false,
                    autocorrect: false,
                    decoration: const InputDecoration(labelText: '账号 / 用户名'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: pwdCtrl,
                    obscureText: obscure,
                    enableSuggestions: false,
                    autocorrect: false,
                    enableIMEPersonalizedLearning: false,
                    decoration: InputDecoration(
                      labelText: '密码 *',
                      suffixIcon: IconButton(
                        onPressed: () => setModal(() => obscure = !obscure),
                        icon: Icon(obscure
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined),
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(
                      spacing: 8,
                      children: [
                        TextButton(
                          onPressed: () => setModal(() {
                            pwdCtrl.text = c.generateStrongPassword();
                            obscure = false;
                          }),
                          child: const Text('生成强密码'),
                        ),
                        TextButton(
                          onPressed: () => setModal(() {
                            pwdCtrl.text = c.generatePassphrase(words: 5);
                            obscure = false;
                          }),
                          child: const Text('生成口令短语'),
                        ),
                      ],
                    ),
                  ),
                  TextField(
                    controller: domainCtrl,
                    enableSuggestions: false,
                    autocorrect: false,
                    decoration: const InputDecoration(labelText: '域名（如 github.com）'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: urlCtrl,
                    enableSuggestions: false,
                    autocorrect: false,
                    decoration: const InputDecoration(labelText: '网址'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: totpCtrl,
                    enableSuggestions: false,
                    autocorrect: false,
                    enableIMEPersonalizedLearning: false,
                    decoration: const InputDecoration(labelText: 'TOTP 密钥 (Base32)'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: tagsCtrl,
                    enableSuggestions: false,
                    autocorrect: false,
                    decoration: const InputDecoration(labelText: '标签（逗号分隔）'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: notesCtrl,
                    maxLines: 3,
                    enableSuggestions: false,
                    autocorrect: false,
                    enableIMEPersonalizedLearning: false,
                    decoration: const InputDecoration(labelText: '备注'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dc, false),
                child: const Text('取消')),
            FilledButton(
              onPressed: () {
                if (titleCtrl.text.trim().isEmpty || pwdCtrl.text.isEmpty) {
                  return;
                }
                Navigator.pop(dc, true);
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
      ),
    );

    if (saved == true) {
      final tags = tagsCtrl.text
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      final newId = c.saveEntry(
        entryId: index?.entryId,
        title: titleCtrl.text.trim(),
        domain: domainCtrl.text.trim(),
        url: urlCtrl.text.trim(),
        username: userCtrl.text.trim(),
        tags: tags,
        password: pwdCtrl.text,
        totpSecret: totpCtrl.text.trim(),
        notes: notesCtrl.text,
      );
      _selectEntry(newId);
    }
  }

  Future<void> _openSecurityDialog() async {
    await showDialog<void>(
      context: context,
      builder: (dc) => AlertDialog(
        title: const Text('安全与备份'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('状态锚点：${c.vaultAnchor ?? "-"}',
                    style: TextStyle(fontSize: 12.5, color: context.ink)),
                const SizedBox(height: 6),
                Text('防截屏隔离：${_captureLabel(c.captureProtectionMode)}',
                    style: TextStyle(fontSize: 12.5, color: context.subtle)),
                const SizedBox(height: 6),
                Text(
                  '安全边界说明：系统级防截屏可拦截常见录屏与截屏工具，但无法阻止外部相机拍屏或系统级 Root/无障碍读取；部分 Android 定制系统剪贴板历史可能忽略敏感标记。',
                  style: TextStyle(fontSize: 11.5, color: context.subtle),
                ),
                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed: () {
                    Navigator.pop(dc);
                    unawaited(_openChangePasswordPath1());
                  },
                  child: const Text('修改主密码（日常，保留现有纸质恢复密钥）'),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: () {
                    Navigator.pop(dc);
                    unawaited(_openRotateDekPath2());
                  },
                  child: const Text('紧急轮换全部密钥（路径二，全库重加密）'),
                ),
                const SizedBox(height: 8),
                FilledButton.tonal(
                  onPressed: () {
                    Navigator.pop(dc);
                    unawaited(_handleExportArchive());
                  },
                  child: const Text('导出 .ycvault 冷备份'),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: () {
                    Navigator.pop(dc);
                    unawaited(_handleColdImportDialog());
                  },
                  child: const Text('从 .ycvault 冷恢复'),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dc), child: const Text('关闭')),
        ],
      ),
    );
  }

  String _captureLabel(String mode) => switch (mode) {
        'exclude' => 'WDA_EXCLUDEFROMCAPTURE（隐藏窗口防截屏）',
        'monitor' => 'WDA_MONITOR（旧版 Win10 黑框降级）',
        'secure' => 'Android FLAG_SECURE',
        _ => '未启用',
      };

  Future<void> _openChangePasswordPath1() async {
    final pwdCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (dc) => _DialogScope(
        controllers: [pwdCtrl, confirmCtrl],
        child: AlertDialog(
        title: const Text('修改主密码（路径一）'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('日常改密仅重包 DEK，现有纸质恢复密钥继续有效。',
                style: TextStyle(fontSize: 12.5)),
            const SizedBox(height: 10),
            TextField(
              controller: pwdCtrl,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              enableIMEPersonalizedLearning: false,
              decoration: const InputDecoration(labelText: '新主密码（至少 12 位）'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: confirmCtrl,
              obscureText: true,
              enableSuggestions: false,
              autocorrect: false,
              enableIMEPersonalizedLearning: false,
              decoration: const InputDecoration(labelText: '确认新主密码'),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dc, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(dc, true),
              child: const Text('确认修改')),
        ],
      ),
      ),
    );
    if (ok == true) {
      if (pwdCtrl.text != confirmCtrl.text) {
        _toast('两次输入的主密码不一致');
      } else {
        try {
          await c.changePasswordPath1(pwdCtrl.text);
          _toast('主密码已更新');
        } catch (e) {
          _toast('$e');
        }
      }
    }
  }

  Future<void> _openRotateDekPath2() async {
    final pwdCtrl = TextEditingController();
    final recCtrl = TextEditingController();
    var forceNew = true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dc) => _DialogScope(
        controllers: [pwdCtrl, recCtrl],
        child: StatefulBuilder(
          builder: (dc, setModal) => AlertDialog(
          title: const Text('紧急轮换全部密钥（路径二）'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: pwdCtrl,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                enableIMEPersonalizedLearning: false,
                decoration: const InputDecoration(labelText: '新主密码（至少 12 位）'),
              ),
              const SizedBox(height: 10),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: forceNew,
                onChanged: (v) => setModal(() => forceNew = v ?? true),
                title: const Text('同时生成新恢复密钥（作废旧恢复密钥）'),
              ),
              if (!forceNew)
                TextField(
                  controller: recCtrl,
                  maxLines: 2,
                  enableSuggestions: false,
                  autocorrect: false,
                  enableIMEPersonalizedLearning: false,
                  decoration: const InputDecoration(labelText: '输入现有恢复密钥以重包'),
                ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dc, false),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(dc, true),
                child: const Text('开始轮换')),
          ],
        ),
      ),
      ),
    );
    if (ok == true) {
      try {
        final activeKey = await c.rotateDekPath2(
          newPassword: pwdCtrl.text,
          existingRecoveryKeyInput: forceNew ? null : recCtrl.text,
          forceNewRecoveryKey: forceNew,
        );
        if (!mounted) return;
        if (forceNew) {
          await _showRecoveryKeyDialog(activeKey);
        } else {
          c.sodium.memzeroBytes(activeKey);
          _toast('密钥轮换完成');
        }
      } catch (e) {
        _toast('$e');
      }
    }
  }

  Future<void> _handleExportArchive() async {
    try {
      final bytes = c.exportColdArchive();
      final stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '')
          .split('.')
          .first;
      final fileName = 'vault_$stamp.ycvault';
      String? outPath;
      if (Platform.isWindows) {
        outPath = await FilePicker.platform.saveFile(
          dialogTitle: '导出 .ycvault 冷备份',
          fileName: fileName,
          type: FileType.custom,
          allowedExtensions: const ['ycvault'],
        );
      } else {
        final dir = Directory('/storage/emulated/0/Download/YuanChuan');
        if (dir.existsSync() ||
            (() {
              try {
                dir.createSync(recursive: true);
                return true;
              } catch (_) {
                return false;
              }
            })()) {
          outPath = p.join(dir.path, fileName);
        } else {
          final appDir = await getExternalStorageDirectory() ??
              await getApplicationSupportDirectory();
          outPath = p.join(appDir.path, fileName);
        }
      }
      if (outPath == null || outPath.isEmpty) return;
      await File(outPath).writeAsBytes(bytes, flush: true);
      _toast('冷备份已导出至：$outPath');
    } catch (e) {
      _toast('导出失败：$e');
    }
  }

  Future<void> _handleColdImportDialog() async {
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: '选择 .ycvault 冷备份文件',
      type: FileType.any,
      withData: true,
    );
    if (picked == null || picked.files.isEmpty) return;
    final file = picked.files.single;
    final bytes = file.bytes ??
        (file.path != null ? await File(file.path!).readAsBytes() : null);
    if (bytes == null) return;

    if (!mounted) return;
    final credCtrl = TextEditingController();
    final newPwdCtrl = TextEditingController();
    var useRecovery = false;

    final ok = await showDialog<bool>(
      context: context,
      builder: (dc) => _DialogScope(
        controllers: [credCtrl, newPwdCtrl],
        child: StatefulBuilder(
          builder: (dc, setModal) => AlertDialog(
          title: const Text('从 .ycvault 冷恢复'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('主密码')),
                  ButtonSegment(value: true, label: Text('恢复密钥')),
                ],
                selected: {useRecovery},
                onSelectionChanged: (v) =>
                    setModal(() => useRecovery = v.first),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: credCtrl,
                obscureText: !useRecovery,
                maxLines: useRecovery ? 3 : 1,
                enableSuggestions: false,
                autocorrect: false,
                enableIMEPersonalizedLearning: false,
                decoration: InputDecoration(
                    labelText: useRecovery ? '恢复密钥（Base32 或 24 词）' : '原主密码'),
              ),
              if (useRecovery) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: newPwdCtrl,
                  obscureText: true,
                  enableSuggestions: false,
                  autocorrect: false,
                  enableIMEPersonalizedLearning: false,
                  decoration: const InputDecoration(
                      labelText: '设置新主密码（恢复密钥导入必填，至少 12 位）'),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dc, false),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(dc, true),
                child: const Text('开始恢复')),
          ],
        ),
      ),
      ),
    );

    if (ok == true) {
      try {
        final activeKey = await c.importColdArchive(
          ycv1Bytes: bytes,
          masterPassword: useRecovery ? null : credCtrl.text,
          recoveryKeyInput: useRecovery ? credCtrl.text : null,
          newMasterPassword: useRecovery ? newPwdCtrl.text : null,
        );
        if (!mounted) return;
        if (!useRecovery) {
          await _showRecoveryKeyDialog(activeKey);
        } else {
          c.sodium.memzeroBytes(activeKey);
          _toast('冷恢复成功');
        }
      } catch (e) {
        _toast('冷恢复失败：$e');
      }
    }
  }

  Future<void> _showRecoveryKeyDialog(Uint8List recoveryKey32) async {
    final crockford = RecoveryKeyCodec.encodeCrockford(c.sodium, recoveryKey32);
    final words = RecoveryKeyCodec.encodeBip39(c.sodium, recoveryKey32);
    c.sodium.memzeroBytes(recoveryKey32);

    var useBip39 = true;
    var confirmed = false;
    final verifyCtrl = TextEditingController();

    bool verifyMatches() {
      final input = verifyCtrl.text.trim();
      if (useBip39) {
        final parts = input.toLowerCase().split(RegExp(r'\s+'));
        return parts.length == 2 &&
            parts[0] == words.first &&
            parts[1] == words.last;
      } else {
        final clean =
            input.toUpperCase().replaceAll(RegExp(r'[\s\-]'), '');
        final raw = crockford.replaceAll('-', '');
        return clean == '${raw.substring(0, 4)}${raw.substring(raw.length - 4)}';
      }
    }

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dc) => _DialogScope(
        controllers: [verifyCtrl],
        child: StatefulBuilder(
          builder: (dc, setModal) {
          final canFinish = confirmed && verifyMatches();
          return AlertDialog(
            title: const Text('请立即抄写并保存恢复密钥'),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      '此恢复密钥仅展示这一次。请抄写到纸上或离线保管，切勿保存在同一台设备或云盘。',
                      style: TextStyle(fontSize: 12.5),
                    ),
                    const SizedBox(height: 12),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: true, label: Text('24 词 BIP-39')),
                        ButtonSegment(
                            value: false, label: Text('Crockford Base32')),
                      ],
                      selected: {useBip39},
                      onSelectionChanged: (v) => setModal(() {
                        useBip39 = v.first;
                        verifyCtrl.clear();
                      }),
                    ),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: context.chip,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: SelectableText(
                        useBip39 ? words.join(' ') : crockford,
                        style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: context.ink),
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: () => unawaited(c.copySecret(
                            useBip39 ? words.join(' ') : crockford)),
                        icon: const Icon(Icons.copy_rounded, size: 16),
                        label: const Text('安全复制（30 秒清空）'),
                      ),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: confirmed,
                      onChanged: (v) =>
                          setModal(() => confirmed = v ?? false),
                      title: const Text('我已离线抄写并妥善保存'),
                    ),
                    TextField(
                      controller: verifyCtrl,
                      enableSuggestions: false,
                      autocorrect: false,
                      enableIMEPersonalizedLearning: false,
                      onChanged: (_) => setModal(() {}),
                      decoration: InputDecoration(
                        labelText: useBip39
                            ? '抄写验证：输入第 1 词和第 24 词（空格隔开）'
                            : '抄写验证：输入首 4 位和末 4 位字符',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              FilledButton(
                onPressed: canFinish ? () => Navigator.pop(dc) : null,
                child: const Text('我已妥善保存'),
              ),
            ],
          );
        },
      ),
      ),
    );
  }
}

class _DialogScope extends StatefulWidget {
  const _DialogScope({required this.controllers, required this.child});

  final List<TextEditingController> controllers;
  final Widget child;

  @override
  State<_DialogScope> createState() => _DialogScopeState();
}

class _DialogScopeState extends State<_DialogScope> {
  @override
  void dispose() {
    for (final ctrl in widget.controllers) {
      ctrl.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
