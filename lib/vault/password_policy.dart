import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:unorm_dart/unorm_dart.dart' as unorm;

import 'bip39_wordlist.dart';
import 'sodium_ffi.dart';

class PasswordValidationException implements Exception {
  PasswordValidationException(this.message);
  final String message;

  @override
  String toString() => 'PasswordValidationException: $message';
}

/// Master password normalization, bounds enforcement, and entropy check (RFC v2.4).
class PasswordPolicy {
  PasswordPolicy._();

  /// Bundled normalization version (`unorm_dart 0.3.4`, Unicode NFKC).
  static const int normVersion = 0x01;
  static const int minCodePoints = 12;
  static const int maxUtf8Bytes = 1024;
  static const double minEntropyBits = 48.0;

  static const Set<String> _commonWeakLower = <String>{
    'password1234',
    'password12345',
    '123456789012',
    'qwertyuiop12',
    'admin1234567',
    'letmein12345',
    'iloveyou1234',
    'welcome12345',
  };

  /// Normalizes a master password using NFKC -> UTF-8 without trimming whitespace.
  ///
  /// Enforces non-empty, `>= 12` Unicode code points, no NUL (`\u0000`), and `<= 1024` UTF-8 bytes.
  static Uint8List normalizeToUtf8(String rawPassword) {
    if (rawPassword.isEmpty) {
      throw PasswordValidationException('Master password cannot be empty');
    }
    if (rawPassword.contains('\u0000')) {
      throw PasswordValidationException(
          'Master password must not contain NUL (\\u0000)');
    }
    // Never trim() — preserve leading/trailing spaces per RFC v2.4 §3.1.
    final normalized = unorm.nfkc(rawPassword);
    if (normalized.runes.length < minCodePoints) {
      throw PasswordValidationException(
          'Master password must be at least $minCodePoints Unicode code points');
    }
    final utf8Bytes = Uint8List.fromList(utf8.encode(normalized));
    if (utf8Bytes.length > maxUtf8Bytes) {
      throw PasswordValidationException(
          'Master password exceeds $maxUtf8Bytes UTF-8 bytes');
    }
    return utf8Bytes;
  }

  /// Validates strength for newly created/changed master passwords (zxcvbn-class checks).
  static void validateNewPassword(String rawPassword) {
    final utf8Bytes = normalizeToUtf8(rawPassword);
    try {
      final normalized = unorm.nfkc(rawPassword);
      final lower = normalized.toLowerCase();

      if (_commonWeakLower.contains(lower)) {
        throw PasswordValidationException(
            'Password matches a well-known weak pattern');
      }
      if (RegExp(r'^\d+$').hasMatch(normalized)) {
        throw PasswordValidationException(
            'Pure numeric PINs/passwords are not permitted');
      }
      if (_isKeyboardOrAlphaSequence(lower)) {
        throw PasswordValidationException(
            'Password is a predictable sequence');
      }
      final estBits = estimateEntropyBits(normalized);
      if (estBits < minEntropyBits) {
        throw PasswordValidationException(
            'Estimated password entropy (${estBits.toStringAsFixed(1)} bits) is below $minEntropyBits bits');
      }
    } finally {
      utf8Bytes.fillRange(0, utf8Bytes.length, 0);
    }
  }

  /// Estimates password entropy in bits using unique-rune pool and repetition penalty.
  static double estimateEntropyBits(String normalized) {
    final runes = normalized.runes.toList();
    if (runes.isEmpty) return 0;

    var hasLower = false;
    var hasUpper = false;
    var hasDigit = false;
    var hasSymbol = false;
    var hasNonAscii = false;

    for (final r in runes) {
      if (r >= 0x61 && r <= 0x7A) {
        hasLower = true;
      } else if (r >= 0x41 && r <= 0x5A) {
        hasUpper = true;
      } else if (r >= 0x30 && r <= 0x39) {
        hasDigit = true;
      } else if (r < 0x80) {
        hasSymbol = true;
      } else {
        hasNonAscii = true;
      }
    }

    var pool = 0;
    if (hasLower) pool += 26;
    if (hasUpper) pool += 26;
    if (hasDigit) pool += 10;
    if (hasSymbol) pool += 32;
    if (hasNonAscii) pool += 64;
    if (pool < 2) pool = 2;

    final uniqueCount = runes.toSet().length;
    final diversityRatio = uniqueCount / runes.length;
    // Penalize common "Word1234" suffix pattern.
    var effectiveLen = runes.length.toDouble();
    if (RegExp(r'^[a-zA-Z]+\d{2,6}$').hasMatch(normalized)) {
      effectiveLen *= 0.55;
    }
    return effectiveLen *
        (math.log(pool) / math.ln2) *
        (0.4 + 0.6 * diversityRatio);
  }

  static bool _isKeyboardOrAlphaSequence(String lower) {
    const seqs = <String>[
      'abcdefghijklmnopqrstuvwxyz',
      '01234567890123456789',
      'qwertyuiopasdfghjklzxcvbnm',
    ];
    for (final s in seqs) {
      if (s.contains(lower) || s.split('').reversed.join().contains(lower)) {
        return true;
      }
    }
    return false;
  }

  /// Generates a high-entropy Diceware-style passphrase using CSPRNG and BIP-39 words.
  static String generateDicewarePassphrase(SodiumFfi sodium,
      {int wordCount = 6}) {
    if (wordCount < 5) {
      throw ArgumentError.value(wordCount, 'wordCount', 'Must be >= 5');
    }
    final words = <String>[];
    for (var i = 0; i < wordCount; i++) {
      final idx = _uniformRandomBelow(sodium, kBip39EnglishWords.length);
      words.add(kBip39EnglishWords[idx]);
    }
    return words.join('-');
  }

  static int _uniformRandomBelow(SodiumFfi sodium, int bound) {
    final limit = (0xFFFFFFFF ~/ bound) * bound;
    while (true) {
      final b = sodium.randomBytes(4);
      final v = (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
      if (v < limit) return v % bound;
    }
  }
}
