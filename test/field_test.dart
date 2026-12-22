/// Fixed-limb field arithmetic (field.dart) against
/// BigInt as oracle: edges (0, 1, p-1, maximum carry)
/// and deterministic pseudo-random values. A carry bug
/// here could let an invalid signature verify, so the
/// oracle decides every case.
library;

import 'dart:math';

import 'package:ndart/curve.dart';
import 'package:ndart/field.dart';
import 'package:test/test.dart';

void main() {
  final edges = <BigInt>[
    BigInt.zero,
    BigInt.one,
    BigInt.two,
    p - BigInt.one,
    p - BigInt.two,
    (BigInt.one << 255),
    (BigInt.one << 256) - BigInt.one - (BigInt.one << 32) - BigInt.from(977),
    BigInt.parse(
          'fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe',
          radix: 16,
        ) %
        p,
    BigInt.parse(
      '00000000ffffffff00000000ffffffff00000000ffffffff00000000ffffffff',
      radix: 16,
    ),
    BigInt.parse(
          'ffffffff00000000ffffffff00000000ffffffff00000000ffffffff00000000',
          radix: 16,
        ) %
        p,
  ];
  final rng = Random(20261220);
  BigInt randomBelowP() {
    var v = BigInt.zero;
    for (var i = 0; i < 8; i++) {
      v = (v << 32) | BigInt.from(rng.nextInt(0x100000000));
    }
    return v % p;
  }

  final values = [...edges, for (var i = 0; i < 300; i++) randomBelowP()];

  test('conversion round-trips', () {
    for (final v in values) {
      expect(feToBig(feFromBig(v)), v);
    }
  });

  test('add/sub/neg/mul/sqr match BigInt mod p', () {
    for (var i = 0; i < values.length; i++) {
      final a = values[i];
      final b = values[(i * 37 + 11) % values.length];
      final fa = feFromBig(a);
      final fb = feFromBig(b);
      expect(feToBig(feAdd(fa, fb)), (a + b) % p, reason: 'add $i');
      expect(feToBig(feSub(fa, fb)), (a - b) % p, reason: 'sub $i');
      expect(feToBig(feNeg(fa)), (-a) % p, reason: 'neg $i');
      expect(feToBig(feMul(fa, fb)), (a * b) % p, reason: 'mul $i');
      expect(feToBig(feSqr(fa)), (a * a) % p, reason: 'sqr $i');
      expect(feIsZero(fa), a == BigInt.zero);
      expect(feEquals(fa, fb), a == b);
    }
    // Every edge pair multiplies correctly (maximum
    // carry lives in (p-1)*(p-1) and all-ones limbs).
    for (final a in edges) {
      for (final b in edges) {
        expect(feToBig(feMul(feFromBig(a), feFromBig(b))), (a * b) % p);
      }
    }
  });

  test('inverse and pow match BigInt', () {
    for (final v in values.take(40)) {
      if (v == BigInt.zero) continue;
      expect(feToBig(feInv(feFromBig(v))), v.modInverse(p));
    }
    final a = values[13];
    expect(
      feToBig(fePow(feFromBig(a), BigInt.from(12345))),
      a.modPow(BigInt.from(12345), p),
    );
    expect(feToBig(fePow(feFromBig(a), BigInt.zero)), BigInt.one);
  });
}
