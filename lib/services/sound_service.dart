import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

/// 可选轻柔提示音定义。
class NotificationSound {
  const NotificationSound(this.id, this.label);
  final String id;
  final String label;
}

const List<NotificationSound> notificationSounds = [
  NotificationSound('dew', '晨露水滴'),
  NotificationSound('velvet', '绒布双音'),
  NotificationSound('kalimba', '暖木卡林巴'),
  NotificationSound('chime', '云端风铃'),
  NotificationSound('bubble', '眠兔气泡'),
  NotificationSound('felt', '晚风轻拨'),
  NotificationSound('mute', '静音'),
];

const String defaultNotificationSoundId = 'dew';

String normalizeSoundId(String? id) {
  for (final s in notificationSounds) {
    if (s.id == id) return s.id;
  }
  return defaultNotificationSoundId;
}

String notificationSoundLabel(String id) {
  for (final s in notificationSounds) {
    if (s.id == id) return s.label;
  }
  return '晨露水滴';
}

/// Android 8+ 通知渠道创建后不能修改声音，因此每种音效映射到独立渠道 ID。
String androidMessageChannelId(String soundId) =>
    'msg_v3_${normalizeSoundId(soundId)}';

String androidTodoChannelId(String soundId) =>
    'todo_v3_${normalizeSoundId(soundId)}';

typedef _PlaySoundWNative = Int32 Function(
  Pointer<Utf16> pszSound,
  IntPtr hmod,
  Uint32 fdwSound,
);
typedef _PlaySoundWDart = int Function(
  Pointer<Utf16> pszSound,
  int hmod,
  int fdwSound,
);

_PlaySoundWDart? _winPlaySound;

/// 播放本地轻柔提示音（Windows 走 winmm.dll PlaySoundW；Android 走系统/raw 预览）。
class SoundService {
  SoundService._();

  static const _androidChannel = MethodChannel('local_file_drop/system');
  static String todoSoundId = defaultNotificationSoundId;
  static const _sndAsync = 0x0001;
  static const _sndNoDefault = 0x0002;
  static const _sndFilename = 0x00020000;

  static String? resolveWindowsSoundPath(String soundId) {
    final normalized = normalizeSoundId(soundId);
    if (normalized == 'mute' || !Platform.isWindows) return null;
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final fileName = '$normalized.wav';
    final candidates = [
      '$exeDir${Platform.pathSeparator}sounds${Platform.pathSeparator}$fileName',
      '${Directory.current.path}${Platform.pathSeparator}assets${Platform.pathSeparator}sounds${Platform.pathSeparator}$fileName',
    ];
    for (final path in candidates) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  static Future<void> play(String soundId) async {
    final normalized = normalizeSoundId(soundId);
    if (normalized == 'mute') return;
    if (Platform.isWindows) {
      final path = resolveWindowsSoundPath(normalized);
      if (path == null) return;
      try {
        final fn = _winPlaySound ??= DynamicLibrary.open('winmm.dll')
            .lookupFunction<_PlaySoundWNative, _PlaySoundWDart>('PlaySoundW');
        final wide = path.toNativeUtf16();
        try {
          fn(wide, 0, _sndAsync | _sndNoDefault | _sndFilename);
        } finally {
          calloc.free(wide);
        }
      } catch (_) {}
      return;
    }
    if (Platform.isAndroid) {
      try {
        await _androidChannel
            .invokeMethod<void>('previewSound', {'sound': normalized});
      } catch (_) {}
    }
  }
}
