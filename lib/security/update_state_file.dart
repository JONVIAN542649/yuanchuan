// App update anti-downgrade state file (YCUS) codec, extracted from
// lib/vault/vault_format.dart during the vault decoupling. The binary
// format is frozen: YCUS magic, format version 2, HMAC-SHA256 trailer.
// Encoding/decoding logic is byte-for-byte identical to the original.
import 'dart:convert';
import 'dart:typed_data';

import 'sodium_ffi.dart';

/// Frozen YCUS format version (formerly VaultFormat.formatVersion).
const int _appUpdateStateFormatVersion = 2;

class VaultFormatException implements Exception {
  VaultFormatException(this.message);
  final String message;

  @override
  String toString() => 'VaultFormatException: $message';
}

/// Binary big-endian writer.

class VaultByteWriter {
  final BytesBuilder _builder = BytesBuilder(copy: false);

  int get length => _builder.length;

  void writeBytes(List<int> bytes) => _builder.add(bytes);

  void writeAscii(String s) => _builder.add(ascii.encode(s));

  void writeU8(int value) {
    if (value < 0 || value > 0xFF) {
      throw ArgumentError.value(value, 'u8');
    }
    _builder.addByte(value);
  }

  void writeU16(int value) {
    if (value < 0 || value > 0xFFFF) {
      throw ArgumentError.value(value, 'u16');
    }
    final bd = ByteData(2)..setUint16(0, value, Endian.big);
    _builder.add(bd.buffer.asUint8List());
  }

  void writeU32(int value) {
    if (value < 0 || value > 0xFFFFFFFF) {
      throw ArgumentError.value(value, 'u32');
    }
    final bd = ByteData(4)..setUint32(0, value, Endian.big);
    _builder.add(bd.buffer.asUint8List());
  }

  void writeU64(BigInt value) {
    if (value < BigInt.zero || value > VaultU64.maxValue) {
      throw ArgumentError.value(value, 'u64');
    }
    final out = Uint8List(8);
    var v = value;
    for (var i = 7; i >= 0; i--) {
      out[i] = (v & BigInt.from(0xFF)).toInt();
      v = v >> 8;
    }
    _builder.add(out);
  }

  void writeLengthPrefixed(List<int> bytes) {
    writeU32(bytes.length);
    writeBytes(bytes);
  }

  void writeLengthPrefixedUtf8(String text) {
    writeLengthPrefixed(utf8.encode(text));
  }

  Uint8List toBytes() => _builder.toBytes();
}

/// Binary big-endian reader with strict bounds & trailing-bytes enforcement.

class VaultByteReader {
  VaultByteReader(this.bytes);

  final Uint8List bytes;
  int _offset = 0;

  int get offset => _offset;
  int get remaining => bytes.length - _offset;

  void ensureRemaining(int needed) {
    if (needed < 0 || remaining < needed) {
      throw VaultFormatException(
          'Unexpected EOF: need $needed bytes, have $remaining at offset $_offset');
    }
  }

  void ensureExactEnd() {
    if (_offset != bytes.length) {
      throw VaultFormatException(
          'Trailing garbage bytes detected: $remaining extra bytes after offset $_offset');
    }
  }

  Uint8List readBytes(int count) {
    ensureRemaining(count);
    final slice = Uint8List.sublistView(bytes, _offset, _offset + count);
    _offset += count;
    return Uint8List.fromList(slice);
  }

  String readAscii(int count) {
    final slice = readBytes(count);
    try {
      return ascii.decode(slice, allowInvalid: false);
    } on FormatException catch (e) {
      throw VaultFormatException('Invalid ASCII magic bytes: ${e.message}');
    }
  }

  int readU8() {
    ensureRemaining(1);
    return bytes[_offset++];
  }

  int readU16() {
    ensureRemaining(2);
    final bd = ByteData.sublistView(bytes, _offset, _offset + 2);
    _offset += 2;
    return bd.getUint16(0, Endian.big);
  }

  int readU32() {
    ensureRemaining(4);
    final bd = ByteData.sublistView(bytes, _offset, _offset + 4);
    _offset += 4;
    return bd.getUint32(0, Endian.big);
  }

  BigInt readU64() {
    ensureRemaining(8);
    var v = BigInt.zero;
    for (var i = 0; i < 8; i++) {
      v = (v << 8) | BigInt.from(bytes[_offset + i]);
    }
    _offset += 8;
    return v;
  }
}

/// Unsigned 64-bit integer helpers for JSON decimal string serialization (RFC v2.4 H8).

class VaultU64 {
  VaultU64._();

  static final BigInt maxValue = (BigInt.one << 64) - BigInt.one;
  static final RegExp _decimalRegex = RegExp(r'^(0|[1-9]\d*)$');

  static String encode(BigInt value) {
    if (value < BigInt.zero || value > maxValue) {
      throw VaultFormatException('u64 out of range: $value');
    }
    return value.toString();
  }

  static BigInt decode(Object? raw, {String field = 'u64'}) {
    if (raw is! String) {
      throw VaultFormatException(
          'Field "$field" must be unsigned decimal string, got ${raw.runtimeType}');
    }
    if (!_decimalRegex.hasMatch(raw)) {
      throw VaultFormatException('Invalid u64 decimal string "$raw" in "$field"');
    }
    final parsed = BigInt.parse(raw);
    if (parsed < BigInt.zero || parsed > maxValue) {
      throw VaultFormatException('Field "$field" overflows u64: $raw');
    }
    return parsed;
  }
}

/// `update_state/app_update_state.bin` (`YCUS`, host-level anti-downgrade, RFC v2.4 Bug 3).
class AppUpdateStateFile {
  AppUpdateStateFile({
    required this.maxSeenBuildNumber,
    required this.lastCheckedUtcSec,
  });

  final int maxSeenBuildNumber;
  final BigInt lastCheckedUtcSec;

  Uint8List encode(SodiumFfi sodium, Uint8List macKey32) {
    final body = (VaultByteWriter()
          ..writeAscii('YCUS')
          ..writeU32(_appUpdateStateFormatVersion)
          ..writeU32(maxSeenBuildNumber)
          ..writeU64(lastCheckedUtcSec))
        .toBytes();
    final mac = sodium.hmacSha256(macKey32, body);
    return Uint8List.fromList(<int>[...body, ...mac]);
  }

  static AppUpdateStateFile decodeAndVerify(
      SodiumFfi sodium, Uint8List macKey32, Uint8List raw) {
    if (raw.length != 52) {
      throw VaultFormatException('YCUS must be 52 bytes, got ${raw.length}');
    }
    final body = Uint8List.sublistView(raw, 0, 20);
    final mac = Uint8List.sublistView(raw, 20, 52);
    if (!sodium.hmacSha256Verify(macKey32, body, mac)) {
      throw VaultFormatException('YCUS HMAC verification failed');
    }
    final r = VaultByteReader(raw);
    if (r.readAscii(4) != 'YCUS') {
      throw VaultFormatException('Invalid YCUS magic');
    }
    final ver = r.readU32();
    if (ver != _appUpdateStateFormatVersion) {
      throw VaultFormatException('Unsupported YCUS version: $ver');
    }
    final maxBuild = r.readU32();
    final checkedSec = r.readU64();
    r.readBytes(32); // mac
    r.ensureExactEnd();
    return AppUpdateStateFile(
      maxSeenBuildNumber: maxBuild,
      lastCheckedUtcSec: checkedSec,
    );
  }
}
