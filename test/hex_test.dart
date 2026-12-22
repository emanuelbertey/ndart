// Hex <-> bytes: lowercase/uppercase, empty, odd and invalid.
import 'package:ndart/hex.dart';
import 'package:test/test.dart';

void main() {
  test('hexToBytes and bytesToHex round trip', () {
    expect(hexToBytes(''), isEmpty);
    expect(hexToBytes('00ff10ab'), [0, 255, 16, 171]);
    expect(hexToBytes('00FF10AB'), [0, 255, 16, 171]);
    expect(bytesToHex([0, 255, 16, 171]), '00ff10ab');
    expect(hexToBytes('ab' * 32).length, 32);
  });

  test('odd length drops the last character', () {
    expect(hexToBytes('abc'), [171]);
  });

  test('invalid character: FormatException', () {
    expect(() => hexToBytes('zz'), throwsFormatException);
    expect(() => hexToBytes('0g'), throwsFormatException);
    expect(() => hexToBytes(' 0'), throwsFormatException);
    // Non-ASCII: outside the nibble table, also invalid.
    expect(() => hexToBytes('0ñ'), throwsFormatException);
    expect(() => hexToBytes('ñ0'), throwsFormatException);
  });

  test('isLowercaseHex: exact length, only 0-9a-f', () {
    expect(isLowercaseHex('0123456789abcdef' * 4, 64), isTrue);
    expect(isLowercaseHex('ab' * 64, 128), isTrue);
    expect(isLowercaseHex('', 0), isTrue);
    // Different length, uppercase, non-hex and non-ASCII: false,
    // same as the RegExp ^[0-9a-f]+$ with checked length.
    expect(isLowercaseHex('ab' * 31, 64), isFalse);
    expect(isLowercaseHex('ab' * 33, 64), isFalse);
    expect(isLowercaseHex('AB' * 32, 64), isFalse);
    expect(isLowercaseHex('gh' * 32, 64), isFalse);
    expect(isLowercaseHex('añ' * 32, 64), isFalse);
    expect(isLowercaseHex('a ' * 32, 64), isFalse);
  });

  test('isLowercaseHex with own length: NEG hex of any size', () {
    // The NIP-77 handler validates with length = h.length (and parity
    // aside): same result as the old RegExp ^[0-9a-f]*$.
    bool valid(String h) => h.length.isEven && isLowercaseHex(h, h.length);
    expect(valid(''), isTrue);
    expect(valid('ab12' * 30000), isTrue);
    expect(valid('abc'), isFalse); // odd
    expect(valid('AB12'), isFalse); // uppercase
    expect(valid('${'ab12' * 29999}ab1Z'), isFalse); // invalid at the end
    expect(valid('añ'), isFalse);
  });

  test('the 256 bytes round trip', () {
    final all = [for (var i = 0; i < 256; i++) i];
    expect(hexToBytes(bytesToHex(all)), all);
    expect(bytesToHex(const []), '');
  });

  test('bytesToHex masks to byte, as always', () {
    // Outside 0..255 the low byte is kept (pair table
    // indexed by b & 0xff).
    expect(bytesToHex([256, 511, -1, -256]), '00ffff00');
    expect(
      bytesToHex([for (var i = 0; i < 256; i++) i]),
      [
        for (var i = 0; i < 256; i++) i.toRadixString(16).padLeft(2, '0'),
      ].join(),
    );
  });

  test('arithmetic hexToBytes: every character against int.parse', () {
    // The formula (c & 0xf) + (c >> 6) * 9 only holds after
    // validating; every code unit up to 300 is swept in both
    // positions against the int.parse reference.
    for (var c = 0; c < 300; c++) {
      final ch = String.fromCharCode(c);
      final valid = '0123456789abcdefABCDEF'.contains(ch);
      for (final s in ['${ch}a', 'a$ch']) {
        if (valid) {
          expect(hexToBytes(s), [int.parse(s, radix: 16)], reason: s);
        } else {
          expect(() => hexToBytes(s), throwsFormatException, reason: s);
        }
      }
    }
    // The error names the first invalid character, as before.
    expect(
      () => hexToBytes('zg'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('z'),
        ),
      ),
    );
    expect(
      () => hexToBytes('0g'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('g'),
        ),
      ),
    );
  });
}
