import 'package:flutter/services.dart';

/// Win32 RegisterHotKey 修饰键位。
const modAlt = 0x0001;
const modControl = 0x0002;
const modShift = 0x0004;
const modWin = 0x0008;

/// Flutter 按键 → Windows 虚拟键码。不支持的键返回 null。
int? windowsVirtualKey(LogicalKeyboardKey key) {
  final id = key.keyId;
  if (id >= 0x61 && id <= 0x7a) return id - 0x20; // a-z
  if (id >= 0x30 && id <= 0x39) return id; // 0-9
  const functionKeys = [
    LogicalKeyboardKey.f1,
    LogicalKeyboardKey.f2,
    LogicalKeyboardKey.f3,
    LogicalKeyboardKey.f4,
    LogicalKeyboardKey.f5,
    LogicalKeyboardKey.f6,
    LogicalKeyboardKey.f7,
    LogicalKeyboardKey.f8,
    LogicalKeyboardKey.f9,
    LogicalKeyboardKey.f10,
    LogicalKeyboardKey.f11,
    LogicalKeyboardKey.f12,
  ];
  final index = functionKeys.indexOf(key);
  if (index >= 0) return 0x70 + index;
  if (key == LogicalKeyboardKey.printScreen) return 0x2C;
  if (key == LogicalKeyboardKey.space) return 0x20;
  if (key == LogicalKeyboardKey.insert) return 0x2D;
  if (key == LogicalKeyboardKey.pause) return 0x13;
  return null;
}

bool isStandaloneKey(int vk) => (vk >= 0x70 && vk <= 0x7B) || vk == 0x2C;

String virtualKeyName(int vk) {
  if ((vk >= 0x41 && vk <= 0x5A) || (vk >= 0x30 && vk <= 0x39)) {
    return String.fromCharCode(vk);
  }
  if (vk >= 0x70 && vk <= 0x7B) return 'F${vk - 0x6F}';
  return switch (vk) {
    0x2C => 'PrtSc',
    0x20 => 'Space',
    0x2D => 'Insert',
    0x13 => 'Pause',
    _ => '0x${vk.toRadixString(16)}',
  };
}

String hotkeyLabel(int mods, int vk) {
  if (vk == 0) return '未设置';
  return [
    if ((mods & modControl) != 0) 'Ctrl',
    if ((mods & modAlt) != 0) 'Alt',
    if ((mods & modShift) != 0) 'Shift',
    if ((mods & modWin) != 0) 'Win',
    virtualKeyName(vk),
  ].join('+');
}
