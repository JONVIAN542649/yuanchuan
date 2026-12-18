import 'dart:async';
import 'dart:io';

// Keep the Material API used by this Flutter stable project.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../services/update_service.dart';

typedef UpdateDownload = Future<String> Function(
  ReleaseInfo release, {
  void Function(double progress)? onProgress,
});

class UpdateTransfer extends ChangeNotifier {
  UpdateTransfer({UpdateDownload download = UpdateService.download})
      : _download = download;

  final UpdateDownload _download;
  ReleaseInfo? release;
  String? path;
  String? error;
  double progress = 0;
  bool downloading = false;
  bool installing = false;
  bool get busy => downloading || installing;

  bool matches(ReleaseInfo other) =>
      release?.version == other.version &&
      release?.assetUrl == other.assetUrl &&
      release?.sha256 == other.sha256;

  Future<String?> fetch(ReleaseInfo next) async {
    if (busy) return null;
    final cachedPath = path;
    if (matches(next) &&
        cachedPath != null &&
        await File(cachedPath).exists() &&
        !busy &&
        matches(next) &&
        path == cachedPath) {
      return cachedPath;
    }
    if (busy) return null;
    release = next;
    path = null;
    error = null;
    progress = 0;
    downloading = true;
    notifyListeners();
    try {
      path = await _download(
        next,
        onProgress: (value) {
          progress = value.clamp(0.0, 1.0);
          notifyListeners();
        },
      );
      return path;
    } catch (problem) {
      error = '$problem';
      return null;
    } finally {
      downloading = false;
      notifyListeners();
    }
  }

  Future<bool> install(
    ReleaseInfo next,
    Future<void> Function() beforeInstall,
  ) async {
    final file = await fetch(next);
    if (file == null || busy || !matches(next)) return false;
    installing = true;
    error = null;
    notifyListeners();
    try {
      await beforeInstall();
      await UpdateService.install(file, expectedSha256: next.sha256);
      return true;
    } catch (problem) {
      error = '$problem';
      return false;
    } finally {
      installing = false;
      notifyListeners();
    }
  }
}

final appUpdateTransfer = UpdateTransfer();

/// Windows only offers an update here; discovery never downloads the package.
class DesktopUpdateButton extends StatelessWidget {
  const DesktopUpdateButton({
    required this.release,
    required this.onPressed,
    super.key,
  });

  final ReleaseInfo? release;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final available = release;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      child: available == null
          ? const SizedBox.shrink()
          : TextButton.icon(
              key: ValueKey(available.version),
              onPressed: onPressed,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 28),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: const Icon(Icons.system_update_alt_rounded, size: 15),
              label: const Text('更新可用', style: TextStyle(fontSize: 12)),
            ),
    );
  }
}

/// Reopen a download after its original dialog has closed.
class MobileUpdateButton extends StatelessWidget {
  const MobileUpdateButton({required this.beforeInstall, super.key});

  final Future<void> Function() beforeInstall;

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: appUpdateTransfer,
      builder: (context, _) {
        final transfer = appUpdateTransfer;
        final release = transfer.release;
        if (release == null) return const SizedBox.shrink();
        final label = transfer.downloading
            ? '更新下载中'
            : transfer.installing
                ? '正在打开安装器'
                : transfer.error != null
                    ? '更新失败，点此重试'
                    : '更新已下载，点此安装';
        return IconButton(
          tooltip: label,
          onPressed: () => showDialog<bool>(
            context: context,
            builder: (_) =>
                UpdateDialog(release: release, beforeInstall: beforeInstall),
          ),
          icon: transfer.downloading
              ? SizedBox.square(
                  dimension: 19,
                  child: CircularProgressIndicator(
                    value: transfer.progress > 0 ? transfer.progress : null,
                    strokeWidth: 2,
                  ),
                )
              : Icon(
                  transfer.error == null
                      ? Icons.system_update_alt_rounded
                      : Icons.error_outline_rounded,
                ),
        );
      },
    );
  }
}

class UpdateDialog extends StatefulWidget {
  const UpdateDialog({
    required this.release,
    required this.beforeInstall,
    this.startImmediately = false,
    this.transfer,
    this.isAndroid,
    super.key,
  });

  final Future<void> Function() beforeInstall;
  final ReleaseInfo release;
  final bool startImmediately;
  final UpdateTransfer? transfer;
  final bool? isAndroid;

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  UpdateTransfer get transfer => widget.transfer ?? appUpdateTransfer;
  bool get isAndroid => widget.isAndroid ?? Platform.isAndroid;
  bool _installRequested = false;

  @override
  void initState() {
    super.initState();
    if (widget.startImmediately) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_install());
      });
    }
  }

  Future<void> _install() async {
    if (_installRequested || transfer.busy) return;
    setState(() => _installRequested = true);
    try {
      final ok = await transfer.install(widget.release, widget.beforeInstall);
      if (ok && mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) setState(() => _installRequested = false);
    }
  }

  void _background() {
    final current = transfer;
    final release = widget.release;
    Navigator.of(context).pop();
    if (!current.busy) unawaited(current.fetch(release));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: transfer,
      builder: (context, _) {
        final release = widget.release;
        final same = transfer.matches(release);
        final downloading = same && transfer.downloading;
        final installing = same && transfer.installing;
        final ready = same && transfer.path != null;
        final error = same ? transfer.error : null;
        return PopScope(
          canPop: !_installRequested && (!transfer.busy || isAndroid),
          child: AlertDialog(
            title: const Text('发现新版本'),
            content: SizedBox(
              width: 340,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'v${release.version}',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    release.notes.isEmpty ? '修复问题与体验优化' : release.notes,
                    maxLines: 6,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (downloading || installing) ...[
                    const SizedBox(height: 18),
                    LinearProgressIndicator(
                      value: downloading && transfer.progress > 0
                          ? transfer.progress
                          : null,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      installing
                          ? '正在准备安装…'
                          : '下载中 ${(transfer.progress * 100).toStringAsFixed(0)}%',
                    ),
                  ],
                  if (ready && !installing && error == null) ...[
                    const SizedBox(height: 10),
                    const Text('下载完成，等待你确认安装。'),
                  ],
                  if (error != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      error,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    isAndroid
                        ? '后台下载可关闭此窗口并继续使用原传。下载完成后，点主页的更新图标安装。'
                        : '安装时原传会关闭，稍后以新版本重新打开。',
                    style: const TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                ],
              ),
            ),
            actions: [
              if (!ready)
                TextButton(
                  onPressed: transfer.busy
                      ? null
                      : () async {
                          await UpdateService.skip(release.version);
                          if (context.mounted) Navigator.of(context).pop(true);
                        },
                  child: const Text('本次跳过'),
                ),
              TextButton(
                onPressed: isAndroid && !ready
                    ? (_installRequested ||
                            transfer.installing ||
                            (transfer.busy && !same)
                        ? null
                        : _background)
                    : (transfer.busy
                        ? null
                        : () => Navigator.of(context).pop()),
                child: Text(
                  isAndroid && !ready
                      ? (downloading ? '继续后台下载' : '后台下载')
                      : '稍后',
                ),
              ),
              FilledButton(
                onPressed: transfer.busy ? null : _install,
                child: Text(ready ? '立即安装' : '立即更新'),
              ),
            ],
          ),
        );
      },
    );
  }
}
