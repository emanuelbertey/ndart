// Jacobian multiplication must give the same as affine add.
import 'package:ndart/keys.dart';
import 'package:ndart/curve.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/verify.dart';
import 'package:test/test.dart';

void main() {
  test('1G, known 2G, nG infinity, (n-1)G = -G', () {
    expect(multiply(BigInt.one, generator), generator);
    final twoG = multiply(BigInt.two, generator)!;
    expect(
      bytesToHex(toBytes(twoG.$1)),
      'c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5',
    );
    expect(
      bytesToHex(toBytes(twoG.$2)),
      '1ae168fea63dc339a3c58419466ceaee f7f632653266d0e1236431a950cfe52a'
          .replaceAll(' ', ''),
    );
    expect(multiply(n, generator), isNull);
    expect(multiply(BigInt.zero, generator), isNull);
    final fewerG = multiply(n - BigInt.one, generator)!;
    expect(fewerG.$1, generator.$1);
    expect(fewerG.$2, p - generator.$2);
  });

  test('small scalars match repeated add', () {
    var accumulated = null as Point;
    for (var k = 1; k <= 20; k++) {
      accumulated = add(accumulated, generator);
      expect(multiply(BigInt.from(k), generator), accumulated, reason: 'k=$k');
    }
  });

  test('Shamir k1·G + k2·P matches doing it separately', () {
    final point = multiply(BigInt.from(7), generator);
    for (final (k1, k2) in [(0, 0), (1, 0), (0, 5), (13, 29), (255, 128)]) {
      final together = multiplyAndAdd(
        BigInt.from(k1),
        generator,
        BigInt.from(k2),
        point,
      );
      final separate = add(
        multiply(BigInt.from(k1), generator),
        multiply(BigInt.from(k2), point),
      );
      expect(together, separate, reason: 'k1=$k1 k2=$k2');
    }
    // s·G − e·P with large scalars, as in verifying.
    final s = BigInt.parse('fedcba9876543210' * 4, radix: 16);
    final e = BigInt.parse('0123456789abcdef' * 4, radix: 16);
    expect(
      multiplyAndAdd(s, generator, (n - e) % n, point),
      add(multiply(s, generator), multiply((n - e) % n, point)),
    );
  });

  test('wNAF: window edges and split scalars', () {
    // (n-2)G = -2G and (n-7)G = -7G: negative digits at the top.
    final twoG = multiply(BigInt.two, generator)!;
    expect(multiply(n - BigInt.two, generator), (twoG.$1, p - twoG.$2));
    final sevenG = multiply(BigInt.from(7), generator)!;
    expect(multiply(n - BigInt.from(7), generator), (sevenG.$1, p - sevenG.$2));
    // k·G = k1·G + k2·G with k = k1 + k2, fixed large scalars.
    final k1 = BigInt.parse('0123456789abcdef' * 4, radix: 16);
    final k2 = BigInt.parse('fedcba9876543210' * 4, radix: 16);
    expect(
      multiply(k1 + k2, generator),
      add(multiply(k1, generator), multiply(k2, generator)),
    );
    // Shamir with one zero scalar and with both zero.
    expect(
      multiplyAndAdd(BigInt.zero, generator, k2, sevenG),
      multiply(k2, sevenG),
    );
    expect(multiplyAndAdd(BigInt.zero, generator, BigInt.zero, sevenG), isNull);
  });

  test('GLV: k·P matches the generator table', () {
    // P = d·G, so k·P must be (k·d mod n)·G, which comes
    // from the precomputed table: a path independent of the
    // GLV split in _multiplyJacobian. Fixed large scalars
    // (deterministic) and edges where a half can be zero
    // or negative.
    final d = BigInt.parse('1234567890abcdef' * 4, radix: 16);
    final point = multiply(d, generator);
    final scalars = [
      BigInt.one,
      BigInt.two,
      BigInt.from(7),
      n - BigInt.one,
      n - BigInt.two,
      n ~/ BigInt.two,
      BigInt.parse('fedcba9876543210' * 4, radix: 16),
      BigInt.parse('0123456789abcdef' * 4, radix: 16),
      BigInt.parse('a5a5a5a5a5a5a5a5' * 4, radix: 16) % n,
      (BigInt.one << 128) + BigInt.from(12345),
      (BigInt.one << 255) - BigInt.from(6789),
    ];
    for (final k in scalars) {
      expect(
        multiply(k, point),
        multiply((k * d) % n, generator),
        reason: 'k=${k.toRadixString(16)}',
      );
    }
    // Another point and multiplyAndAdd s·G + e·P, as verifying.
    final d2 = BigInt.parse('0f0e0d0c0b0a0908' * 4, radix: 16);
    final point2 = multiply(d2, generator);
    final s = BigInt.parse('13579bdf02468ace' * 4, radix: 16);
    final e = BigInt.parse('2468ace013579bdf' * 4, radix: 16);
    expect(
      multiplyAndAdd(s, generator, e, point2),
      multiply((s + e * d2) % n, generator),
    );
    expect(multiply(e, point2), multiply((e * d2) % n, generator));
  });

  test('toBytes/toInt by blocks: lengths and negatives', () {
    // Reference byte-at-a-time conversions, the old behavior.
    List<int> refBytes(BigInt v, int length) {
      final out = List<int>.filled(length, 0);
      var x = v;
      for (var i = length - 1; i >= 0; i--) {
        out[i] = (x & BigInt.from(0xff)).toInt();
        x >>= 8;
      }
      return out;
    }

    final values = [
      BigInt.zero,
      BigInt.one,
      -BigInt.one,
      BigInt.from(-256),
      n - BigInt.one,
      p,
      (BigInt.one << 300) + BigInt.from(12345),
    ];
    for (final v in values) {
      for (var length = 0; length <= 40; length++) {
        expect(
          toBytes(v, length),
          refBytes(v, length),
          reason: 'v=$v length=$length',
        );
      }
    }
    for (var length = 0; length <= 40; length++) {
      final bytes = toBytes(n - BigInt.one, length);
      var expected = BigInt.zero;
      for (final b in bytes) {
        expected = (expected << 8) | BigInt.from(b);
      }
      expect(toInt(bytes), expected, reason: 'length=$length');
      // A plain list takes the unblocked path, same result.
      expect(toInt(bytes.toList()), expected, reason: 'length=$length');
    }
  });

  test('signing and verifying still works; tampered signature does not', () {
    final keys = NostrKeys.fromPrivateKey('0' * 63 + '1');
    final message = hexToBytes('ab' * 32);
    final signature = keys.sign(message);
    expect(verifySignature(keys.publicKey, message, signature), isTrue);
    final tampered =
        '${signature.substring(0, 127)}'
        '${signature[127] == '0' ? '1' : '0'}';
    expect(verifySignature(keys.publicKey, message, tampered), isFalse);
  });
}
