import 'package:flutter_test/flutter_test.dart';
import 'package:local_file_drop/vault/totp.dart';

void main() {
  test('RFC 6238 SHA-1 TOTP test vectors', () {
    // Secret ASCII "12345678901234567890" -> Base32 GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ
    const secret = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ';
    final t59 = DateTime.fromMillisecondsSinceEpoch(59 * 1000, isUtc: true);
    final res59 = Totp.generate(secret, nowUtc: t59, digits: 8);
    expect(res59.code, equals('94287082'));
    expect(res59.secondsRemaining, equals(1));

    final t59_6 = Totp.generate(secret, nowUtc: t59, digits: 6);
    expect(t59_6.code, equals('287082'));

    final t1111 =
        DateTime.fromMillisecondsSinceEpoch(1111111109 * 1000, isUtc: true);
    final res1111 = Totp.generate(secret, nowUtc: t1111, digits: 8);
    expect(res1111.code, equals('07081804'));
    expect(Totp.generate(secret, nowUtc: t1111, digits: 6).code,
        equals('081804'));
  });

  test('Base32 normalization ignores spaces, hyphens, case, and padding', () {
    final t59 = DateTime.fromMillisecondsSinceEpoch(59 * 1000, isUtc: true);
    final res = Totp.generate(
      'gezd gnbv-gy3t qojq gezd-gnbv gy3t qojq====',
      nowUtc: t59,
    );
    expect(res.code, equals('287082'));
  });
}
