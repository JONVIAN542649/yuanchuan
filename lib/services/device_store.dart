import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/transfer_models.dart';

class DeviceStore extends ChangeNotifier {
  static const _storageKey = 'local_file_drop.trusted_devices';
  static const _remarkKey = 'local_file_drop.device_remarks';
  static const _avatarKey = 'local_file_drop.device_avatars';
  final Map<String, TrustedDevice> _devices = {};
  final Map<String, String> _remarks = {};
  final Map<String, String> _avatars = {};
  final Map<String, Uint8List> _avatarBytes = {};

  /// 我给对方起的备注；没有返回 null。
  String? remarkOf(String id) => _remarks[id];

  /// 对方真实名称（昵称或机型），不含备注。
  String? originalNameOf(String id) => _devices[id]?.name;

  Uint8List? avatarOf(String id) {
    final cached = _avatarBytes[id];
    if (cached != null) return cached;
    final raw = _avatars[id];
    if (raw == null) return null;
    try {
      return _avatarBytes[id] = base64Decode(raw);
    } catch (_) {
      return null;
    }
  }

  Future<void> setRemark(String id, String? remark) async {
    final value = remark?.trim() ?? '';
    if (value.isEmpty) {
      _remarks.remove(id);
    } else {
      _remarks[id] = value;
    }
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_remarkKey, jsonEncode(_remarks));
    notifyListeners();
  }

  Future<void> setAvatar(String id, String avatar) async {
    if (_avatars[id] == avatar) return;
    if (avatar.isEmpty) {
      if (!_avatars.containsKey(id)) return;
      _avatars.remove(id);
    } else {
      _avatars[id] = avatar;
    }
    _avatarBytes.remove(id);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_avatarKey, jsonEncode(_avatars));
    notifyListeners();
  }

  List<TrustedDevice> get devices => List.unmodifiable(_devices.values);

  TrustedDevice? byId(String id) => _devices[id];

  Future<void> load() async {
    final preferences = await SharedPreferences.getInstance();
    for (final entry in [
      (_remarkKey, _remarks),
      (_avatarKey, _avatars),
    ]) {
      try {
        final value = preferences.getString(entry.$1);
        if (value != null) {
          entry.$2.addAll((jsonDecode(value) as Map<String, dynamic>)
              .map((key, v) => MapEntry(key, v as String)));
        }
      } catch (_) {}
    }
    final raw = preferences.getString(_storageKey);
    if (raw == null) return;
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      for (final value in list) {
        final device = TrustedDevice.fromJson(value as Map<String, dynamic>);
        _devices[device.id] = device;
      }
    } catch (_) {
      // 损坏的配置不应阻止应用启动；新配对会重新写入有效配置。
    }
  }

  Future<void> addOrUpdate(TrustedDevice device) async {
    final existing = _devices[device.id];
    if (existing != null && existing.publicKey != device.publicKey) {
      throw StateError('设备密钥发生变化，请先删除旧配对再重新扫码');
    }
    // 旧版本广播不带平台，或本次数据暂缺平台时，保留已识别到的平台。
    final merged = device.platform == 'unknown' && existing != null
        ? device.copyWith(platform: existing.platform)
        : device;
    _devices[device.id] = merged;
    // 同一台设备重装后会以新身份重新配对：同名的旧记录直接替换掉，
    // 不再出现“一台手机两个名字、一个永远离线”。
    final key = merged.name.trim().toLowerCase();
    _devices.removeWhere((id, other) =>
        id != merged.id && other.name.trim().toLowerCase() == key);
    await _save();
    notifyListeners();
  }

  Future<void> remove(String id) async {
    _devices.remove(id);
    _remarks.remove(id);
    _avatars.remove(id);
    _avatarBytes.remove(id);
    await _save();
    notifyListeners();
  }

  Future<void> _save() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      _storageKey,
      jsonEncode(_devices.values.map((device) => device.toJson()).toList()),
    );
  }
}
