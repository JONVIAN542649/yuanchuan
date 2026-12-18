import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:win32/win32.dart' as win;

import '../services/sound_service.dart';

class Reminder {
  const Reminder(this.title, this.at, {this.id, this.done = false});
  final String title;
  final DateTime at;
  final String? id;
  final bool done;

  Reminder copyWith({String? title, DateTime? at, String? id, bool? done}) =>
      Reminder(
        title ?? this.title,
        at ?? this.at,
        id: id ?? this.id,
        done: done ?? this.done,
      );

  Map<String, Object> toMap() => {
        'title': title,
        'at': at.millisecondsSinceEpoch,
        if (id != null) 'id': id!,
        if (done) 'done': true,
      };
  factory Reminder.fromMap(Map data, {String? id}) => Reminder(
        data['title'] as String,
        DateTime.fromMillisecondsSinceEpoch(data['at'] as int),
        id: id ?? data['id'] as String?,
        done: data['done'] == true,
      );
  String get time => at.toLocal().toString().substring(0, 16);
}

abstract interface class ReminderStore {
  Future<void> create(Reminder item);
  Future<List<Reminder>> pending();
  Future<void> delete(Reminder item);
  Future<void> update(Reminder oldItem, Reminder newItem);
  Future<void> setDone(Reminder item, bool done);
}

final ReminderStore reminderStore =
    Platform.isWindows ? WindowsReminders() : AndroidReminders();

class AndroidReminders implements ReminderStore {
  static const _channel = MethodChannel('local_file_drop/reminders');
  @override
  Future<void> create(Reminder item) async {
    if (await _channel.invokeMethod<bool>('create', item.toMap()) != true) {
      throw StateError('alarm');
    }
  }

  @override
  Future<List<Reminder>> pending() async =>
      (await _channel.invokeListMethod<Map>('pending'))!
          .map(Reminder.fromMap)
          .toList();

  @override
  Future<void> delete(Reminder item) async {
    if (item.id == null) return;
    await _channel.invokeMethod<bool>('delete', {'id': item.id});
  }

  @override
  Future<void> update(Reminder oldItem, Reminder newItem) async {
    if (oldItem.id == null) {
      await create(newItem);
      return;
    }
    if (await _channel.invokeMethod<bool>('update', {
          'id': oldItem.id,
          'title': newItem.title,
          'at': newItem.at.millisecondsSinceEpoch,
          'done': newItem.done,
        }) !=
        true) {
      throw StateError('alarm');
    }
  }

  @override
  Future<void> setDone(Reminder item, bool done) async {
    if (item.id == null) return;
    await _channel.invokeMethod<bool>('setDone', {
      'id': item.id,
      'done': done,
    });
  }
}

Future<void> _alert(String title) => Isolate.run(() {
      final body = title.toNativeUtf16();
      final caption = '原传 · 待办'.toNativeUtf16();
      try {
        if (win.MessageBox(0, body, caption,
                win.MB_OK | win.MB_ICONINFORMATION | win.MB_SETFOREGROUND) ==
            0) {
          throw StateError('MessageBox');
        }
      } finally {
        malloc.free(body);
        malloc.free(caption);
      }
    });

/// Each pending item has its own file. An interrupted write never replaces
/// another reminder. Only delete after acknowledgement.
class WindowsReminders implements ReminderStore {
  WindowsReminders(
      {this.directory, this.alert = _alert, this.now = DateTime.now});
  final Directory? directory;
  final Future<void> Function(String) alert;
  final DateTime Function() now;
  Timer? _timer;
  bool _scanning = false;
  final _showing = <String>{};

  Future<Directory> _folder() async =>
      directory ??
      Directory(
          '${(await getApplicationSupportDirectory()).path}/ai-reminders-v1');

  void start() {
    if (_timer?.isActive == true) return;
    _timer =
        Timer.periodic(const Duration(seconds: 10), (_) => unawaited(scan()));
    unawaited(scan());
  }

  void stop() => _timer?.cancel();

  @override
  Future<void> create(Reminder item) async {
    final folder = await _folder();
    await folder.create(recursive: true);
    start();
    final temp =
        File('${folder.path}/${DateTime.now().microsecondsSinceEpoch}.tmp');
    await temp.create(exclusive: true);
    await temp.writeAsString(jsonEncode(item.toMap()), flush: true);
    if (!item.at.isAfter(now())) {
      await temp.delete();
      throw StateError('expired');
    }
    await temp.rename('${temp.path}.json');
  }

  Future<Map<File, Reminder>> _read({bool skipBroken = false}) async {
    final folder = await _folder();
    final result = <File, Reminder>{};
    if (await folder.exists()) {
      await for (final file in folder.list(followLinks: false)) {
        if (file is File && file.path.endsWith('.tmp.json')) {
          try {
            final name = file.uri.pathSegments.last;
            result[file] = Reminder.fromMap(
              jsonDecode(await file.readAsString()) as Map,
              id: name,
            );
          } catch (_) {
            if (!skipBroken && await file.exists()) rethrow;
          }
        }
      }
    }
    return result;
  }

  @override
  Future<List<Reminder>> pending() async => (await _read()).values.toList();

  Future<File?> _findFile(Reminder item) async {
    final items = await _read(skipBroken: true);
    for (final entry in items.entries) {
      if (item.id != null && entry.value.id == item.id) return entry.key;
    }
    for (final entry in items.entries) {
      if (entry.value.title == item.title &&
          entry.value.at.millisecondsSinceEpoch ==
              item.at.millisecondsSinceEpoch) {
        return entry.key;
      }
    }
    return null;
  }

  @override
  Future<void> delete(Reminder item) async {
    final file = await _findFile(item);
    if (file != null && await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<void> update(Reminder oldItem, Reminder newItem) async {
    final file = await _findFile(oldItem);
    if (file == null) {
      await create(newItem);
      return;
    }
    final payload = newItem.copyWith(id: oldItem.id ?? file.uri.pathSegments.last);
    final temp = File('${file.path}.edit.tmp');
    await temp.writeAsString(jsonEncode(payload.toMap()), flush: true);
    await temp.rename(file.path);
  }

  @override
  Future<void> setDone(Reminder item, bool done) async {
    final file = await _findFile(item);
    if (file == null) return;
    final payload = item.copyWith(id: item.id ?? file.uri.pathSegments.last, done: done);
    final temp = File('${file.path}.edit.tmp');
    await temp.writeAsString(jsonEncode(payload.toMap()), flush: true);
    await temp.rename(file.path);
  }

  Future<void> scan() async {
    if (_scanning) return;
    _scanning = true;
    try {
      final items = await _read(skipBroken: true);
      for (final entry in items.entries) {
        if (entry.value.done) continue;
        if (!entry.value.at.isAfter(now()) && _showing.add(entry.key.path)) {
          unawaited(_deliver(entry.key, entry.value));
        }
      }
    } catch (_) {
      // Retry on the next tick if the data directory is unavailable.
    } finally {
      _scanning = false;
    }
  }

  Future<void> _deliver(File file, Reminder item) async {
    try {
      if (alert == _alert) {
        unawaited(SoundService.play(SoundService.todoSoundId));
      }
      await alert('${item.time}\n${item.title}');
      await file.delete();
    } catch (_) {
      // Keep the pending file for retry.
    } finally {
      _showing.remove(file.path);
    }
  }
}
