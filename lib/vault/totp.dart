import 'dart:typed_data';

import 'package:crypto/crypto.dart';

class TotpCode {
  const TotpCode({
    required this.code,
    required this.secondsRemaining,
    required this.period,
  });

  final String code;
  final int secondsRemaining;
  final int period;
}

/// RFC 6238 SHA-1 TOTP generator.
class Totp {
  Totp._();

  static const String _base32Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

  static Uint8List decodeBase32(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[\s\-=]'), '').toUpperCase();
    if (cleaned.isEmpty) {
      throw const FormatException('Empty TOTP Base32 secret');
    }
    var buffer = 0;
    var bitsLeft = 0;
    final out = <int>[];
    for (var i = 0; i < cleaned.length; i++) {
      final val = _base32Alphabet.indexOf(cleaned[i]);
      if (val < 0) {
        throw FormatException('Invalid Base32 character: ${cleaned[i]}');
      }
      buffer = (buffer << 5) | val;
      bitsLeft += 5;
      if (bitsLeft >= 8) {
        bitsLeft -= 8;
        out.add((buffer >> bitsLeft) & 0xFF);
      }
    }
    if (out.isEmpty) {
      throw const FormatException('TOTP secret too short');
    }
    return Uint8List.fromList(out);
  }

  static TotpCode generate(
    String base32Secret, {
    DateTime? nowUtc,
    int digits = 6,
    int period = 30,
  }) {
    final key = decodeBase32(base32Secret);
    final nowSec =
        (nowUtc ?? DateTime.now().toUtc()).millisecondsSinceEpoch ~/ 1000;
    final counter = nowSec ~/ period;
    final remaining = period - (nowSec % period);

    final msg = Uint8List(8);
    var c = counter;
    for (var i = 7; i >= 0; i--) {
      msg[i] = c & 0xFF;
      c >>= 8;
    }

    final digest = Hmac(sha1, key).convert(msg).bytes;
    final offset = digest[digest.length - 1] & 0x0F;
    final binary = ((digest[offset] & 0x7F) << 24) |
        ((digest[offset + 1] & 0xFF) << 16) |
        ((digest[offset + 2] & 0xFF) << 8) |
        (digest[offset + 3] & 0xFF);

    var mod = 1;
    for (var i = 0; i < digits; i++) {
      mod *= 10;
    }
    final code = (binary % mod).toString().padLeft(digits, '0');
    return TotpCode(
      code: code,
      secondsRemaining: remaining,
      period: period,
    );
  }
}
