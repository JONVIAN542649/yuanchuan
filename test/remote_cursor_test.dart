import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/services/remote_cursor.dart';

bool _hasPixel(Uint8List bgra, int b, int g, int r, int a) {
  for (var i = 0; i < bgra.length; i += 4) {
    if (bgra[i] == b &&
        bgra[i + 1] == g &&
        bgra[i + 2] == r &&
        bgra[i + 3] == a) {
      return true;
    }
  }
  return false;
}

int _alphaAt(Uint8List bgra, int x, int y) {
  final idx = (y * RemoteCursor.size + x) * 4;
  return bgra[idx + 3];
}

void main() {
  test('RemoteCursor shapes render 96x96 BGRA with orange core, white halo, black rim', () {
    expect(RemoteCursor.size, 96);
    final shapes = <(String, Uint8List, int, int)>[
      ('arrow', RemoteCursor.buildArrowPixels(), 8, 6),
      ('ibeam', RemoteCursor.buildIBeamPixels(), 48, 48),
      ('hand', RemoteCursor.buildHandPixels(), 36, 8),
    ];

    for (final (name, pixels, testX, testY) in shapes) {
      expect(pixels.length, RemoteCursor.size * RemoteCursor.size * 4,
          reason: '$name buffer size');
      // 橙红核心 #FF4D00 (BGRA: 00, 4D, FF, FF)
      expect(_hasPixel(pixels, 0x00, 0x4D, 0xFF, 0xFF), isTrue,
          reason: '$name has orange-red core');
      // 纯白内描边 #FFFFFF
      expect(_hasPixel(pixels, 0xFF, 0xFF, 0xFF, 0xFF), isTrue,
          reason: '$name has white halo');
      // 纯黑外框 #000000
      expect(_hasPixel(pixels, 0x00, 0x00, 0x00, 0xFF), isTrue,
          reason: '$name has black outer rim');
      // 透明背景
      expect(_hasPixel(pixels, 0x00, 0x00, 0x00, 0x00), isTrue,
          reason: '$name has transparent background');
      // 指针热点附近不透明
      expect(_alphaAt(pixels, testX, testY), 0xFF,
          reason: '$name hotspot area opaque');
    }
  });
}
