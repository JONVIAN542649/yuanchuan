import 'dart:async';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

import '../services/netdisk/baidu.dart';
import '../services/netdisk/common.dart';
import '../services/netdisk/downloader.dart';
import '../services/netdisk/web_login.dart';
import '../theme/app_theme.dart';
import 'open_util.dart';

Future<void> _showWebsite(BuildContext context, NetdiskPlatform platform, {String? shareId}) async {
  String message;
  try {
    await NetdiskWebLogin.openForVerify(platform, shareId: shareId);
    message = '网页已关闭，请重试或刷新。';
  } catch (error) {
    message = error is NetdiskException ? error.message : '打开网页失败：$error';
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }
}

Widget _verifyButton(BuildContext context, NetdiskPlatform platform, {bool verify = true, String? shareId}) =>
    TextButton.icon(
      onPressed: () => _showWebsite(context, platform, shareId: shareId),
      icon: const Icon(Icons.open_in_new_rounded, size: 16),
      label: Text(verify ? (shareId == null ? '检查登录' : '打开分享页') : '打开网页版查看'),
    );

/// 电脑端“下载”页：粘贴百度 / 夸克 / 迅雷分享链接 → 选文件 → 多线程下载。
class NetdiskPage extends StatefulWidget {
  const NetdiskPage({super.key, this.initialLink});

  final String? initialLink;

  @override
  State<NetdiskPage> createState() => _NetdiskPageState();
}

class _Crumb {
  const _Crumb(this.id, this.name);

  final String id;
  final String name;
}

class _NetdiskPageState extends State<NetdiskPage> {
  final _link = TextEditingController();
  final _pwd = TextEditingController();
  final _dl = NetdiskDownloader.instance;

  ShareSession? _session;
  final List<_Crumb> _path = [];
  List<NetdiskFile> _files = [];
  final Set<String> _checked = {};
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _dl.addListener(_changed);
    unawaited(_dl.restore());
    final initial = widget.initialLink;
    if (initial != null && initial.isNotEmpty) {
      _link.text = initial;
      WidgetsBinding.instance.addPostFrameCallback((_) => _parse());
    } else {
      unawaited(_fillFromClipboard());
    }
  }

  @override
  void dispose() {
    _dl.removeListener(_changed);
    _link.dispose();
    _pwd.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _fillFromClipboard() async {
    final text = (await Clipboard.getData('text/plain'))?.text ?? '';
    if (!mounted || _link.text.isNotEmpty) return;
    final share = parseShareLink(text);
    if (share == null) return;
    setState(() {
      _link.text = text.trim();
      if ((share.pwd ?? '').isNotEmpty) _pwd.text = share.pwd!;
    });
  }

  Future<void> _parse() async {
    if (!mounted || _loading) return;
    final share = parseShareLink(_link.text);
    if (share == null) {
      setState(() => _error = '认不出这个链接。支持百度网盘、夸克网盘、迅雷云盘的分享链接');
      return;
    }
    if (_pwd.text.trim().isEmpty && (share.pwd ?? '').isNotEmpty) {
      _pwd.text = share.pwd!;
    }
    setState(() {
      _loading = true;
      _error = null;
      _session = null;
      _files = [];
      _checked.clear();
      _path.clear();
    });
    try {
      final provider = _dl.provider(share.platform);
      final session = await provider.open(share, _pwd.text);
      final files = await provider.list(session, '');
      if (!mounted) return;
      setState(() {
        _session = session;
        _files = files;
        _path.add(_Crumb('', session.title.isEmpty ? share.platform.label : session.title));
      });
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _enter(String id, String name, {int? cutTo}) async {
    final session = _session;
    if (session == null || _loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final files = await _dl.provider(session.platform).list(session, id);
      if (!mounted) return;
      setState(() {
        if (cutTo != null) {
          _path.removeRange(cutTo + 1, _path.length);
        } else {
          _path.add(_Crumb(id, name));
        }
        _files = files;
        _checked.clear();
      });
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _message(Object error) =>
      error is NetdiskException ? error.message : '出错了：$error';

  /// 选中的文件夹递归展开成文件（最多 2000 个）。
  Future<void> _download() async {
    final session = _session;
    if (session == null || _loading) return;
    final chosen = _files.where((f) => _checked.contains(f.id)).toList();
    if (chosen.isEmpty) return;
    setState(() => _loading = true);
    var count = 0;
    final visited = <String>{};
    try {
      final provider = _dl.provider(session.platform);
      final base = NetdiskDownloader.defaultDir;
      Future<void> addAll(List<NetdiskFile> items, String dir) async {
        for (final item in items) {
          if (count >= 2000) return;
          if (item.isDir) {
            if (item.id.isEmpty || !visited.add(item.id)) continue;
            final children = await provider.list(session, item.id);
            await addAll(children, '$dir${Platform.pathSeparator}${NetdiskDownloader.safeName(item.name)}');
          } else {
            _dl.add(session, item, dir: dir);
            count++;
          }
        }
      }

      await addAll(chosen, base);
      if (!mounted) return;
      setState(() => _checked.clear());
      _toast('已加入 $count 个文件，保存到 $base${count == 2000 ? '（达到单次上限）' : ''}');
    } catch (error) {
      _toast(_message(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(Platform.isAndroid ? 4 : 28, 8, 4, 8),
          child: Row(
            children: [
              if (Platform.isAndroid) const BackButton(),
              if (!Platform.isAndroid) Text('网盘下载',
                  style: TextStyle(
                      fontFamily: context.titleFont,
                      fontSize: 22,
                      fontWeight: FontWeight.w600,
                      color: context.ink)),
              const Spacer(),
              TextButton.icon(
                onPressed: () => showDialog<void>(
                    context: context, builder: (_) => const _TempCleanDialog()),
                icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                label: const Text('清理网盘'),
              ),
              TextButton.icon(
                onPressed: () => showDialog<void>(
                    context: context, builder: (_) => const _AccountsDialog()),
                icon: const Icon(Icons.manage_accounts_outlined, size: 19),
                label: const Text('账号'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 10),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _link,
                  enabled: !_loading,
                  onChanged: (text) => _pwd.text = parseShareLink(text)?.pwd ?? '',
                  onSubmitted: (_) => _parse(),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '粘贴百度 / 夸克 / 迅雷分享链接（可以连同提取码整段粘贴）',
                    prefixIcon: const Icon(Icons.link_rounded, size: 19),
                    suffixIcon: IconButton(
                      tooltip: '从剪贴板粘贴',
                      icon: const Icon(Icons.content_paste_rounded, size: 18),
                      onPressed: () async {
                        final text =
                            (await Clipboard.getData('text/plain'))?.text ?? '';
                        if (!mounted || text.isEmpty) return;
                        _link.text = text.trim();
                        final share = parseShareLink(text);
                        _pwd.text = share?.pwd ?? '';
                      },
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: Platform.isAndroid ? 76 : 120,
                child: TextField(
                  controller: _pwd,
                  onSubmitted: (_) => _parse(),
                  decoration: const InputDecoration(
                      isDense: true, hintText: '提取码'),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: _loading ? null : _parse,
                child: const Text('解析'),
              ),
            ],
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(30, 0, 28, 8),
            child: Row(children: [
              Expanded(child: Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error))),
              if (parseShareLink(_link.text)?.platform == NetdiskPlatform.baidu &&
                  BaiduProvider.needsVerification(_error!))
                _verifyButton(context, NetdiskPlatform.baidu, shareId: parseShareLink(_link.text)?.shareId),
            ]),
          ),
        Expanded(
          flex: 5,
          child: _session == null && !_loading
              ? _emptyHint()
              : _fileList(),
        ),
        Divider(height: 1, color: context.line),
        Expanded(flex: 4, child: _taskList()),
      ],
    );
  }

  Widget _emptyHint() => Center(
        child: SingleChildScrollView(child:Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_download_outlined, size: 44, color: context.subtle),
            const SizedBox(height: 10),
            Text('复制分享链接后打开这里，会自动填好',
                style: TextStyle(color: context.subtle)),
            const SizedBox(height: 4),
            Text(Platform.isAndroid ? '目前支持无需登录的分享链接' : '百度和迅雷需要先在右上角“账号”里登录',
                style: TextStyle(color: context.subtle, fontSize: 12.5)),
          ],
        )),
      );

  Widget _fileList() {
    final allChecked =
        _files.isNotEmpty && _files.every((f) => _checked.contains(f.id));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              Checkbox(
                value: allChecked,
                onChanged: _files.isEmpty
                    ? null
                    : (value) => setState(() {
                          if (value == true) {
                            _checked.addAll(_files.map((f) => f.id));
                          } else {
                            _checked.clear();
                          }
                        }),
              ),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < _path.length; i++) ...[
                        if (i > 0)
                          Icon(Icons.chevron_right_rounded,
                              size: 18, color: context.subtle),
                        InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: i == _path.length - 1 || _loading
                              ? null
                              : () => _enter(_path[i].id, _path[i].name, cutTo: i),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 4, vertical: 2),
                            child: Text(_path[i].name,
                                style: TextStyle(
                                    color: i == _path.length - 1
                                        ? context.ink
                                        : context.accent,
                                    fontWeight: FontWeight.w600)),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10),
                  child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                ),
              FilledButton.icon(
                onPressed:
                    _checked.isEmpty || _loading ? null : () => _download(),
                icon: const Icon(Icons.download_rounded, size: 18),
                label: Text(_checked.isEmpty ? '下载' : '下载 ${_checked.length} 项'),
              ),
            ],
          ),
        ),
        Expanded(
          child: _files.isEmpty && !_loading
              ? Center(
                  child: Text('这个文件夹是空的',
                      style: TextStyle(color: context.subtle)))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  itemCount: _files.length,
                  itemBuilder: (context, index) {
                    final file = _files[index];
                    final checked = _checked.contains(file.id);
                    return InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () {
                        if (file.isDir) {
                          unawaited(_enter(file.id, file.name));
                          return;
                        }
                        setState(() {
                          if (checked) {
                            _checked.remove(file.id);
                          } else {
                            _checked.add(file.id);
                          }
                        });
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          children: [
                            Checkbox(
                              value: checked,
                              onChanged: (value) => setState(() {
                                if (value == true) {
                                  _checked.add(file.id);
                                } else {
                                  _checked.remove(file.id);
                                }
                              }),
                            ),
                            Icon(
                                file.isDir
                                    ? Icons.folder_outlined
                                    : Icons.insert_drive_file_outlined,
                                size: 20,
                                color: file.isDir ? context.accent : context.subtle),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(file.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: context.ink)),
                            ),
                            if (!file.isDir)
                              Text(formatBytes(file.size),
                                  style: TextStyle(
                                      fontSize: 12.5, color: context.subtle)),
                            const SizedBox(width: 8),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _taskList() {
    final tasks = _dl.tasks;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 10, 20, 4),
          child: Row(
            children: [
              Text('下载任务',
                  style: TextStyle(
                      fontWeight: FontWeight.w600, color: context.ink)),
              const SizedBox(width: 8),
              Text('${tasks.length}',
                  style: TextStyle(color: context.subtle, fontSize: 12.5)),
              const Spacer(),
              Tooltip(
                message: NetdiskDownloader.defaultDir,
                child: TextButton.icon(
                  onPressed: _pickDir,
                  icon: const Icon(Icons.drive_folder_upload_outlined, size: 18),
                  label: Platform.isAndroid ? const Text('位置') : Text('保存到：${_shortDir(NetdiskDownloader.defaultDir)}'),
                ),
              ),
              if (!Platform.isAndroid) TextButton(
                onPressed: () => _openFolder(NetdiskDownloader.defaultDir),
                child: const Text('打开下载文件夹'),
              ),
              if (Platform.isAndroid)
                IconButton(tooltip:'清除已完成',icon:const Icon(Icons.playlist_remove_rounded),
                    onPressed:tasks.any((t)=>t.state==NdTaskState.done)?_dl.clearFinished:null)
              else TextButton(
                onPressed: tasks.any((t) => t.state == NdTaskState.done)
                    ? _dl.clearFinished
                    : null,
                child: const Text('清除已完成'),
              ),
            ],
          ),
        ),
        Expanded(
          child: tasks.isEmpty
              ? Center(
                  child: Text('还没有下载任务',
                      style: TextStyle(color: context.subtle)))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(24, 0, 20, 12),
                  itemCount: tasks.length,
                  itemBuilder: (context, index) => _taskRow(tasks[index]),
                ),
        ),
      ],
    );
  }

  Widget _taskRow(NdTask task) {
    final failed = task.state == NdTaskState.failed;
    final running = task.state == NdTaskState.running ||
        task.state == NdTaskState.resolving ||
        task.state == NdTaskState.waiting;
    final done = task.state == NdTaskState.done;
    final detail = task.state == NdTaskState.running
        ? '${formatBytes(task.received)} / ${formatBytes(task.total)}'
            '  ·  ${formatBytes(task.speed)}/s'
        : task.stateLabel;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(
              done
                  ? Icons.check_circle_outline
                  : (failed
                      ? Icons.error_outline_rounded
                      : Icons.downloading_rounded),
              size: 20,
              color: done
                  ? AppColors.success
                  : (failed
                      ? Theme.of(context).colorScheme.error
                      : context.accent)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(task.file.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: context.ink)),
                const SizedBox(height: 5),
                if (!done)
                  LinearProgressIndicator(
                    value: task.state == NdTaskState.resolving ||
                            task.state == NdTaskState.waiting
                        ? null
                        : task.progress,
                    minHeight: 3,
                    borderRadius: BorderRadius.circular(3),
                  ),
                const SizedBox(height: 4),
                Text(
                    done
                        ? '${formatBytes(task.total > 0 ? task.total : task.file.size)}  ·  ${task.session.platform.label}'
                        : detail,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12,
                        color: failed
                            ? Theme.of(context).colorScheme.error
                            : context.subtle)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (failed && task.session.platform == NetdiskPlatform.baidu &&
              BaiduProvider.needsVerification(detail))
            TextButton(
              onPressed: () => _openBaiduTask(task),
              child: const Text('打开分享页'),
            ),
          if (running)
            IconButton(
              tooltip: '暂停',
              icon: const Icon(Icons.pause_rounded, size: 20),
              onPressed: () => _dl.pause(task),
            ),
          if (task.state == NdTaskState.paused || failed)
            IconButton(
              tooltip: failed ? '重试' : '继续',
              icon: Icon(failed ? Icons.refresh_rounded : Icons.play_arrow_outlined,
                  size: 20),
              onPressed: () => _dl.resume(task),
            ),
          if (done)
            IconButton(
              tooltip: Platform.isAndroid ? '打开文件' : '在文件夹中显示',
              icon: const Icon(Icons.folder_open_rounded, size: 20),
              onPressed: () => openLocalFile(context,task.savePath),
            ),
          IconButton(
            tooltip: done ? '从列表移除' : '取消并删除',
            icon: const Icon(Icons.close_rounded, size: 19),
            onPressed: () => _dl.remove(task, deleteFile: !done),
          ),
        ],
      ),
    );
  }

  Future<void> _openBaiduTask(NdTask task) async {
    final open = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('在百度网盘打开原分享'),
        content: Text('如网页能正常转存，请将“${task.file.name}”直接保存到“我的网盘 / $netdiskTempDir”，保持文件名不变。关闭网页后可继续下载。手动保存的文件会保留。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('已转存')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('打开分享页')),
        ],
      ),
    );
    if (!mounted || open == null) return;
    try {
      if (open) {
        await NetdiskWebLogin.openForVerify(NetdiskPlatform.baidu, shareId: task.session.shareId);
      }
      if (!mounted || task.state != NdTaskState.failed) return;
      final provider = _dl.provider(NetdiskPlatform.baidu);
      List<NetdiskFile> matches = const [];
      for (final dir in ['/$netdiskTempDir', '/']) {
        try {
          final files = await provider.listTemp(dir);
          matches = files
              .where((item) => BaiduProvider.matchesSavedFile(task.file, item))
              .toList();
          if (matches.isNotEmpty) break;
        } on NetdiskException {
          if (dir == '/') rethrow;
        }
      }
      if (matches.length != 1) {
        throw NetdiskException('未找到同名且大小一致的文件。请检查转存位置（临时目录或网盘根目录），或点击重试。');
      }
      if (!mounted) return;
      final saved = matches.single;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('使用网盘中的文件继续下载？'),
          content: Text('${saved.id}\n${formatBytes(saved.size)}\n请确认这是刚保存的文件。'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('继续下载')),
          ],
        ),
      );
      if (mounted && ok == true) _dl.resumeSaved(task, saved);
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  String _shortDir(String path) {
    final parts = path.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty).toList();
    if (parts.length <= 2) return path;
    return '…\\${parts[parts.length - 2]}\\${parts.last}';
  }

  Future<void> _pickDir() async {
    final action = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('网盘文件保存位置'),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: SelectableText(NetdiskDownloader.defaultDir,
                style: TextStyle(fontSize: 12.5, color: context.subtle)),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialogContext, 'pick'),
            child: const Text('选择文件夹…'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialogContext, 'reset'),
            child: Text('恢复默认（${NetdiskDownloader.systemDir}）'),
          ),
        ],
      ),
    );
    if (action == 'reset') {
      await _dl.setSaveDir(null);
    } else if (action == 'pick') {
      final dir = await FilePicker.platform.getDirectoryPath(
          dialogTitle: '选择网盘文件保存位置',
          initialDirectory: NetdiskDownloader.defaultDir);
      if (dir != null) await _dl.setSaveDir(dir);
    }
    if (mounted) setState(() {});
  }

  Future<void> _openFolder(String path) async {
    await Directory(path).create(recursive: true);
    await Process.run('explorer.exe', [path]);
  }


}

// ───────────── 账号 ─────────────

class _AccountsDialog extends StatefulWidget {
  const _AccountsDialog();

  @override
  State<_AccountsDialog> createState() => _AccountsDialogState();
}

class _AccountsDialogState extends State<_AccountsDialog> {
  final Map<NetdiskPlatform, String?> _status = {};
  NetdiskPlatform? _busy;

  Future<void> _webLogin(NetdiskPlatform platform) async {
    setState(() => _busy = platform);
    try {
      final name = await NetdiskWebLogin.login(platform);
      if (!mounted) return;
      if (name != null) {
        setState(() => _status[platform] = name);
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${platform.label}登录成功')));
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(error is NetdiskException ? error.message : '$error')));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }


  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    for (final platform in NetdiskPlatform.values) {
      final value = await NetdiskAccounts.instance.get(platform);
      _status[platform] = value.isEmpty ? null : '已登录';
    }
    if (mounted) setState(() {});
  }

  Future<void> _logout(NetdiskPlatform platform) async {
    setState(() => _busy = platform);
    try {
      await NetdiskWebLogin.logout(platform);
      if (mounted) setState(() => _status[platform] = null);
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('网盘账号'),
      content: SizedBox(
        width: 500,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final platform in NetdiskPlatform.values)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(platform.label,
                              style: TextStyle(
                                  fontWeight: FontWeight.w600, color: context.ink)),
                          Text(_status[platform] ?? '未登录',
                              style: TextStyle(
                                  fontSize: 12.5,
                                  color: _status[platform] == null
                                      ? context.subtle
                                      : AppColors.success)),
                        ],
                      ),
                    ),
                    if (_status[platform] != null)
                      TextButton(
                        onPressed: _busy == null ? () => _logout(platform) : null,
                        child: const Text('退出'),
                      ),
                    FilledButton(
                      onPressed: _busy != null || !NetdiskWebLogin.supported
                          ? null
                          : () => _webLogin(platform),
                      child: Text(_busy == platform
                          ? '登录中…'
                          : (_status[platform] == null ? '登录' : '更换')),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            Text(!NetdiskWebLogin.supported ? '此设备暂不支持网页登录。可使用无需登录的分享链接。' : '点“登录”会打开网盘官网，扫码或输密码登录后自动保存并关闭窗口，'
                '登录失效时可在这里重新登录。登录信息只保存在这台电脑的加密存储里。'
                '夸克不登录也能下 50MB 以内的文件。',
                style: TextStyle(fontSize: 12, color: context.subtle)),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('关闭')),
      ],
    );
  }
}

// ───────────── 清理网盘 ─────────────

/// 浏览自己的网盘，勾选删除。默认打开“原传临时转存”文件夹（有的话），
/// 也能回到根目录清理别的东西（比如转存的内容）。
class _TempCleanDialog extends StatefulWidget {
  const _TempCleanDialog();

  @override
  State<_TempCleanDialog> createState() => _TempCleanDialogState();
}

class _Crumb2 {
  const _Crumb2(this.id, this.name);

  final String id;
  final String name;
}

class _TempCleanDialogState extends State<_TempCleanDialog> {
  NetdiskPlatform _platform = NetdiskPlatform.quark;
  List<NetdiskFile>? _files;
  final List<_Crumb2> _path = [];
  final Set<String> _checked = {};
  bool _loading = false;
  String? _error;

  NetdiskProvider get _provider =>
      NetdiskDownloader.instance.provider(_platform);

  @override
  void initState() {
    super.initState();
    unawaited(_openRoot());
  }

  /// 保留根目录上下文，只有临时目录确实有内容时才自动进入。
  Future<void> _openRoot() async {
    _path
      ..clear()
      ..add(const _Crumb2('', '我的网盘'));
    await _load(autoEnterTemp: true);
  }

  String get _rootDirId => _platform == NetdiskPlatform.baidu ? '/' : '';

  Future<void> _load({bool autoEnterTemp = false}) async {
    setState(() {
      _loading = true;
      _error = null;
      _files = null;
      _checked.clear();
    });
    try {
      final dirId = _path.last.id.isEmpty ? _rootDirId : _path.last.id;
      var files = await _provider.listTemp(dirId == '/' ? '' : dirId);
      if (autoEnterTemp) {
        final temp = files
            .where((f) => f.isDir && f.name == netdiskTempDir)
            .toList();
        if (temp.isNotEmpty) {
          final contents = await _provider.listTemp(temp.first.id);
          if (contents.isNotEmpty) {
            _path.add(_Crumb2(temp.first.id, netdiskTempDir));
            files = contents;
          }
        }
      }
      if (mounted) setState(() => _files = files);
    } catch (error) {
      if (mounted) {
        setState(() =>
            _error = error is NetdiskException ? error.message : '$error');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _delete() async {
    final files = _files;
    if (files == null) return;
    final chosen = files.where((f) => !f.protected && _checked.contains(f.id)).toList();
    if (chosen.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('删除 ${chosen.length} 项？'),
        content: Text('将从${_platform.label}的“${_path.map((item) => item.name).join(' / ')}”删除以下内容，可能无法恢复。\n'
            '${chosen.take(5).map((f) => f.name).join('\n')}'
            '${chosen.length > 5 ? '\n…' : ''}'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialogContext).colorScheme.error),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _loading = true);
    try {
      await _provider.deleteTemp(chosen);
      if (mounted) await _load();
    } catch (error) {
      if (mounted) {
        final message = error is NetdiskException ? error.message : '$error';
        await _load();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final files = _files ?? const <NetdiskFile>[];
    final selectable = files.where((f) => !f.protected);
    final all = selectable.isNotEmpty && selectable.every((f) => _checked.contains(f.id));
    return AlertDialog(
      title: const Text('清理网盘'),
      content: SizedBox(
        width: 560,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('下载时文件会先转存到“$netdiskTempDir”，这里有文件时自动进入；'
                '点上面的路径可以回到网盘根目录，清理其他文件。',
                style: TextStyle(fontSize: 12.5, color: context.subtle)),
            const SizedBox(height: 10),
            SegmentedButton<NetdiskPlatform>(
              segments: [
                for (final item in NetdiskPlatform.values)
                  ButtonSegment(value: item, label: Text(item.label)),
              ],
              selected: {_platform},
              onSelectionChanged: _loading
                  ? null
                  : (value) {
                      setState(() => _platform = value.first);
                      unawaited(_openRoot());
                    },
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Checkbox(
                  value: all,
                  onChanged: selectable.isEmpty || _loading
                      ? null
                      : (v) => setState(() {
                            if (v == true) {
                              _checked.addAll(selectable.map((f) => f.id));
                            } else {
                              _checked.clear();
                            }
                          }),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (var i = 0; i < _path.length; i++) ...[
                          if (i > 0)
                            Icon(Icons.chevron_right_rounded,
                                size: 18, color: context.subtle),
                          InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: i == _path.length - 1 || _loading
                                ? null
                                : () {
                                    _path.removeRange(i + 1, _path.length);
                                    unawaited(_load());
                                  },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 4, vertical: 2),
                              child: Text(_path[i].name,
                                  style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: i == _path.length - 1
                                          ? context.ink
                                          : context.accent)),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                Text('${files.length} 项',
                    style: TextStyle(fontSize: 12.5, color: context.subtle)),
                IconButton(
                  tooltip: '刷新',
                  onPressed: _loading ? null : () => _load(),
                  icon: const Icon(Icons.refresh_rounded, size: 19),
                ),
              ],
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null || files.isEmpty
                      ? Center(
                          child: SingleChildScrollView(
                            child: Column(mainAxisSize: MainAxisSize.min, children: [
                              Text(_error ?? (_path.length == 1 ? '网盘根目录未显示文件' : '这个文件夹是空的'),
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: _error == null ? context.subtle : Theme.of(context).colorScheme.error)),
                              if (_path.length > 1)
                                TextButton(onPressed: () {
                                  _path.removeRange(1, _path.length);
                                  unawaited(_load());
                                }, child: const Text('返回我的网盘')),
                              _verifyButton(context, _platform, verify: _platform == NetdiskPlatform.baidu && _error != null),
                            ]),
                          ),
                        )
                          : ListView(
                              children: [
                                for (final file in files)
                                  ListTile(
                                    dense: true,
                                    leading: Checkbox(
                                      value: _checked.contains(file.id),
                                      onChanged: file.protected ? null : (v) => setState(() {
                                        if (v == true) {
                                          _checked.add(file.id);
                                        } else {
                                          _checked.remove(file.id);
                                        }
                                      }),
                                    ),
                                    title: Row(
                                      children: [
                                        Icon(
                                            file.isDir
                                                ? Icons.folder_outlined
                                                : Icons
                                                    .insert_drive_file_outlined,
                                            size: 19,
                                            color: file.isDir
                                                ? context.accent
                                                : context.subtle),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(file.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis),
                                        ),
                                      ],
                                    ),
                                    subtitle: file.protected ? const Text("系统目录，仅可进入") : file.isDir
                                        ? null
                                        : Text(formatBytes(file.size)),
                                    trailing: file.isDir
                                        ? const Icon(Icons.chevron_right_rounded)
                                        : null,
                                    onTap: () {
                                      if (file.isDir) {
                                        _path.add(_Crumb2(file.id, file.name));
                                        unawaited(_load());
                                      } else {
                                        setState(() {
                                          if (!_checked.remove(file.id)) {
                                            _checked.add(file.id);
                                          }
                                        });
                                      }
                                    },
                                  ),
                              ],
                            ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        FilledButton(
          onPressed: _checked.isEmpty || _loading ? null : _delete,
          child: Text(_checked.isEmpty ? '删除' : '删除 ${_checked.length} 项'),
        ),
      ],
    );
  }
}
