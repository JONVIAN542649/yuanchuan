import 'dart:typed_data';

import 'bip39_wordlist.dart';
import 'sodium_ffi.dart';

class RecoveryKeyException implements Exception {
  RecoveryKeyException(this.message);
  final String message;

  @override
  String toString() => 'RecoveryKeyException: $message';
}

/// Lossless dual-view codecs (Crockford Base32 & 24-word BIP-39) for 256-bit Recovery Keys,
/// plus the Vault State Anchor formatter (RFC v2.4).
///
/// Both views encode/decode the EXACT same 32-byte raw entropy (no PBKDF2 wallet derivation).
class RecoveryKeyCodec {
  RecoveryKeyCodec._();

  static const String _crockfordAlphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  static final Map<int, int> _crockfordDecode = _buildCrockfordMap();
  static final Map<String, int> _bip39Index = _buildBip39Map();

  static Map<int, int> _buildCrockfordMap() {
    final map = <int, int>{};
    for (var i = 0; i < _crockfordAlphabet.length; i++) {
      final c = _crockfordAlphabet.codeUnitAt(i);
      map[c] = i;
      final lower = _crockfordAlphabet[i].toLowerCase().codeUnitAt(0);
      map[lower] = i;
    }
    // Crockford aliases: I/i/L/l -> 1, O/o -> 0.
    map['I'.codeUnitAt(0)] = 1;
    map['i'.codeUnitAt(0)] = 1;
    map['L'.codeUnitAt(0)] = 1;
    map['l'.codeUnitAt(0)] = 1;
    map['O'.codeUnitAt(0)] = 0;
    map['o'.codeUnitAt(0)] = 0;
    return map;
  }

  static Map<String, int> _buildBip39Map() {
    final map = <String, int>{};
    for (var i = 0; i < kBip39EnglishWords.length; i++) {
      map[kBip39EnglishWords[i]] = i;
    }
    return map;
  }

  /// Encodes 32B raw entropy to grouped Crockford Base32 with 16-bit SHA-256 check suffix.
  ///
  /// 32B entropy + 2B checksum = 34B = 272 bits -> 55 Base32 chars (11 groups of 5).
  static String encodeCrockford(SodiumFfi sodium, Uint8List entropy32) {
    if (entropy32.length != 32) {
      throw ArgumentError.value(entropy32.length, 'entropy32.length');
    }
    final hash = sodium.sha256(entropy32);
    final payload = Uint8List(34);
    payload.setRange(0, 32, entropy32);
    payload[32] = hash[0];
    payload[33] = hash[1];

    final raw = _encodeCrockfordBits(payload, 55);
    final groups = <String>[];
    for (var i = 0; i < raw.length; i += 5) {
      groups.add(raw.substring(i, i + 5));
    }
    return groups.join('-');
  }

  static Uint8List decodeCrockford(SodiumFfi sodium, String encoded) {
    final cleaned = encoded.replaceAll(RegExp(r'[\s\-]'), '');
    if (cleaned.length != 55) {
      throw RecoveryKeyException(
          'Expected 55 Crockford Base32 characters, got ${cleaned.length}');
    }
    final bits = <int>[];
    for (var i = 0; i < cleaned.length; i++) {
      final v = _crockfordDecode[cleaned.codeUnitAt(i)];
      if (v == null) {
        throw RecoveryKeyException(
            'Invalid Crockford Base32 character at index $i');
      }
      for (var b = 4; b >= 0; b--) {
        bits.add((v >> b) & 1);
      }
    }
    // 55 * 5 = 275 bits; last 3 padding bits must be 0.
    for (var i = 272; i < 275; i++) {
      if (bits[i] != 0) {
        throw RecoveryKeyException('Non-zero trailing padding bits');
      }
    }
    final payload = Uint8List(34);
    for (var i = 0; i < 34; i++) {
      var byteVal = 0;
      for (var b = 0; b < 8; b++) {
        byteVal = (byteVal << 1) | bits[i * 8 + b];
      }
      payload[i] = byteVal;
    }
    final entropy32 = Uint8List.fromList(payload.sublist(0, 32));
    final expectedHash = sodium.sha256(entropy32);
    if (payload[32] != expectedHash[0] || payload[33] != expectedHash[1]) {
      throw RecoveryKeyException('Crockford Base32 checksum mismatch');
    }
    return entropy32;
  }

  /// Encodes 32B raw entropy as 24 BIP-39 English words (256-bit entropy + 8-bit SHA-256 checksum).
  static List<String> encodeBip39(SodiumFfi sodium, Uint8List entropy32) {
    if (entropy32.length != 32) {
      throw ArgumentError.value(entropy32.length, 'entropy32.length');
    }
    final checksumByte = sodium.sha256(entropy32)[0];
    final bits = List<int>.filled(264, 0);
    for (var i = 0; i < 32; i++) {
      final byteVal = entropy32[i];
      for (var b = 0; b < 8; b++) {
        bits[i * 8 + b] = (byteVal >> (7 - b)) & 1;
      }
    }
    for (var b = 0; b < 8; b++) {
      bits[256 + b] = (checksumByte >> (7 - b)) & 1;
    }

    final words = <String>[];
    for (var w = 0; w < 24; w++) {
      var idx = 0;
      for (var b = 0; b < 11; b++) {
        idx = (idx << 1) | bits[w * 11 + b];
      }
      words.add(kBip39EnglishWords[idx]);
    }
    return words;
  }

  static Uint8List decodeBip39(SodiumFfi sodium, List<String> words) {
    if (words.length != 24) {
      throw RecoveryKeyException(
          'Expected 24 BIP-39 words, got ${words.length}');
    }
    final bits = List<int>.filled(264, 0);
    for (var w = 0; w < 24; w++) {
      final normalizedWord = words[w].trim().toLowerCase();
      final idx = _bip39Index[normalizedWord];
      if (idx == null) {
        throw RecoveryKeyException('Unknown BIP-39 word at position ${w + 1}');
      }
      for (var b = 0; b < 11; b++) {
        bits[w * 11 + b] = (idx >> (10 - b)) & 1;
      }
    }

    final entropy32 = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      var byteVal = 0;
      for (var b = 0; b < 8; b++) {
        byteVal = (byteVal << 1) | bits[i * 8 + b];
      }
      entropy32[i] = byteVal;
    }
    var checksum = 0;
    for (var b = 0; b < 8; b++) {
      checksum = (checksum << 1) | bits[256 + b];
    }
    final expectedChecksum = sodium.sha256(entropy32)[0];
    if (checksum != expectedChecksum) {
      throw RecoveryKeyException('BIP-39 checksum mismatch');
    }
    return entropy32;
  }

  /// Formats the Vault State Anchor (RFC v2.4 H6):
  /// `E<dekEpoch>-H<headerRevision>-<16-char Crockford Base32(manifestHash[0..10]) formatted 4x4>`.
  static String formatVaultAnchor({
    required int dekEpoch,
    required int headerRevision,
    required Uint8List manifestHash32,
  }) {
    if (manifestHash32.length != 32) {
      throw ArgumentError.value(
          manifestHash32.length, 'manifestHash32.length', 'Must be 32B');
    }
    final prefix10 = Uint8List.sublistView(manifestHash32, 0, 10);
    final raw16 = _encodeCrockfordBits(prefix10, 16);
    final grouped =
        '${raw16.substring(0, 4)}-${raw16.substring(4, 8)}-${raw16.substring(8, 12)}-${raw16.substring(12, 16)}';
    return 'E$dekEpoch-H$headerRevision-$grouped';
  }

  static String _encodeCrockfordBits(Uint8List bytes, int charCount) {
    final totalBits = bytes.length * 8;
    final out = StringBuffer();
    for (var c = 0; c < charCount; c++) {
      var val = 0;
      for (var b = 0; b < 5; b++) {
        final bitIdx = c * 5 + b;
        final bit = bitIdx < totalBits
            ? (bytes[bitIdx >> 3] >> (7 - (bitIdx & 7))) & 1
            : 0;
        val = (val << 1) | bit;
      }
      out.write(_crockfordAlphabet[val]);
    }
    return out.toString();
  }
}
