/// Field arithmetic modulo the secp256k1 prime
/// p = 2^256 - 2^32 - 977, in fixed 8x32-bit limbs
/// instead of [BigInt]: a field element is an
/// [Int64List] of 8 limbs, little-endian, each in
/// [0, 2^32), always reduced below p. This is the
/// arithmetic signature verification spends its time
/// in (~1,500 multiplications per verification);
/// measured AOT on this VM, one multiply-and-reduce
/// went from ~0.32 us with BigInt (native code, but
/// heap objects and variable length) to ~0.08 us with
/// unrolled limbs.
///
/// Overflow: Dart `int` is signed 64-bit and wraps
/// silently in AOT. A limb product is at most
/// (2^32-1)^2, and the schoolbook accumulator adds one
/// existing limb and one carry (each at most 2^32-1):
/// the unsigned total is at most 2^64-1, exactly
/// representable in 64 bits, so the wrapped signed
/// value carries the correct bit pattern and `>>>`
/// (logical shift) plus the 32-bit mask recover carry
/// and low limb exactly. The fold accumulators stay
/// far below that bound. `test/field_test.dart` checks
/// every operation against BigInt as oracle, edges
/// included (0, 1, p-1, maximum carry). Native only:
/// on the web Dart ints are doubles and this would
/// break, as would the relay's SQLite FFI.
library;

import 'dart:typed_data';

/// A field element: 8 little-endian 32-bit limbs in an
/// [Int64List], value in [0, p).
typedef Fe = Int64List;

const _mask32 = 0xffffffff;

/// Zero and one, shared: field operations never mutate
/// their inputs, so sharing is safe.
final feZero = Int64List(8);
final feOne = Int64List(8)..[0] = 1;

/// [v] (in [0, p)) as limbs.
Fe feFromBig(BigInt v) {
  final f = Int64List(8);
  var x = v;
  final m = BigInt.from(_mask32);
  for (var i = 0; i < 8; i++) {
    f[i] = (x & m).toInt();
    x >>= 32;
  }
  return f;
}

/// Limbs back to the integer they encode.
BigInt feToBig(Fe f) {
  var v = BigInt.zero;
  for (var i = 7; i >= 0; i--) {
    v = (v << 32) | BigInt.from(f[i]);
  }
  return v;
}

/// Whether [a] is zero.
bool feIsZero(Fe a) =>
    (a[0] | a[1] | a[2] | a[3] | a[4] | a[5] | a[6] | a[7]) == 0;

/// Whether [a] equals [b] (both reduced).
bool feEquals(Fe a, Fe b) {
  var diff = 0;
  for (var i = 0; i < 8; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// `a + b mod p` (unrolled like [feMul]).
Fe feAdd(Fe a, Fe b) {
  final r = Int64List(8);
  var cur = 0;
  var carry = 0;
  cur = a[0] + b[0] + carry;
  r[0] = cur & _mask32;
  carry = cur >>> 32;
  cur = a[1] + b[1] + carry;
  r[1] = cur & _mask32;
  carry = cur >>> 32;
  cur = a[2] + b[2] + carry;
  r[2] = cur & _mask32;
  carry = cur >>> 32;
  cur = a[3] + b[3] + carry;
  r[3] = cur & _mask32;
  carry = cur >>> 32;
  cur = a[4] + b[4] + carry;
  r[4] = cur & _mask32;
  carry = cur >>> 32;
  cur = a[5] + b[5] + carry;
  r[5] = cur & _mask32;
  carry = cur >>> 32;
  cur = a[6] + b[6] + carry;
  r[6] = cur & _mask32;
  carry = cur >>> 32;
  cur = a[7] + b[7] + carry;
  r[7] = cur & _mask32;
  carry = cur >>> 32;
  // Subtract p when the sum reached it (carry out, or
  // no borrow subtracting); keep the sum otherwise.
  final d = Int64List(8);
  var borrow = 0;
  var v0 = r[0] - 4294966319 - borrow;
  if (v0 < 0) {
    v0 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  d[0] = v0;
  var v1 = r[1] - 4294967294 - borrow;
  if (v1 < 0) {
    v1 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  d[1] = v1;
  var v2 = r[2] - 4294967295 - borrow;
  if (v2 < 0) {
    v2 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  d[2] = v2;
  var v3 = r[3] - 4294967295 - borrow;
  if (v3 < 0) {
    v3 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  d[3] = v3;
  var v4 = r[4] - 4294967295 - borrow;
  if (v4 < 0) {
    v4 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  d[4] = v4;
  var v5 = r[5] - 4294967295 - borrow;
  if (v5 < 0) {
    v5 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  d[5] = v5;
  var v6 = r[6] - 4294967295 - borrow;
  if (v6 < 0) {
    v6 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  d[6] = v6;
  var v7 = r[7] - 4294967295 - borrow;
  if (v7 < 0) {
    v7 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  d[7] = v7;
  return (carry != 0 || borrow == 0) ? d : r;
}

/// `a - b mod p` (unrolled like [feMul]).
Fe feSub(Fe a, Fe b) {
  final r = Int64List(8);
  var borrow = 0;
  var v0 = a[0] - b[0] - borrow;
  if (v0 < 0) {
    v0 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  r[0] = v0;
  var v1 = a[1] - b[1] - borrow;
  if (v1 < 0) {
    v1 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  r[1] = v1;
  var v2 = a[2] - b[2] - borrow;
  if (v2 < 0) {
    v2 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  r[2] = v2;
  var v3 = a[3] - b[3] - borrow;
  if (v3 < 0) {
    v3 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  r[3] = v3;
  var v4 = a[4] - b[4] - borrow;
  if (v4 < 0) {
    v4 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  r[4] = v4;
  var v5 = a[5] - b[5] - borrow;
  if (v5 < 0) {
    v5 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  r[5] = v5;
  var v6 = a[6] - b[6] - borrow;
  if (v6 < 0) {
    v6 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  r[6] = v6;
  var v7 = a[7] - b[7] - borrow;
  if (v7 < 0) {
    v7 += 0x100000000;
    borrow = 1;
  } else {
    borrow = 0;
  }
  r[7] = v7;
  if (borrow == 0) return r;
  var cur = 0;
  var carry = 0;
  cur = r[0] + 4294966319 + carry;
  r[0] = cur & _mask32;
  carry = cur >>> 32;
  cur = r[1] + 4294967294 + carry;
  r[1] = cur & _mask32;
  carry = cur >>> 32;
  cur = r[2] + 4294967295 + carry;
  r[2] = cur & _mask32;
  carry = cur >>> 32;
  cur = r[3] + 4294967295 + carry;
  r[3] = cur & _mask32;
  carry = cur >>> 32;
  cur = r[4] + 4294967295 + carry;
  r[4] = cur & _mask32;
  carry = cur >>> 32;
  cur = r[5] + 4294967295 + carry;
  r[5] = cur & _mask32;
  carry = cur >>> 32;
  cur = r[6] + 4294967295 + carry;
  r[6] = cur & _mask32;
  carry = cur >>> 32;
  cur = r[7] + 4294967295 + carry;
  r[7] = cur & _mask32;
  carry = cur >>> 32;
  return r;
}

/// `-a mod p`.
Fe feNeg(Fe a) => feIsZero(a) ? feZero : feSub(feZero, a);

/// `a * b mod p`: 8x8 schoolbook into 16 limbs, then
/// the pseudo-Mersenne fold (2^256 = 2^32 + 977 mod p)
/// and one conditional subtraction of p. Unrolled
/// with local variables: the loop form over lists
/// measured ~3x slower, near BigInt.
Fe feMul(Fe a, Fe b) {
  final a0 = a[0], a1 = a[1], a2 = a[2], a3 = a[3];
  final a4 = a[4], a5 = a[5], a6 = a[6], a7 = a[7];
  final b0 = b[0], b1 = b[1], b2 = b[2], b3 = b[3];
  final b4 = b[4], b5 = b[5], b6 = b[6], b7 = b[7];
  var t0 = 0;
  var t1 = 0;
  var t2 = 0;
  var t3 = 0;
  var t4 = 0;
  var t5 = 0;
  var t6 = 0;
  var t7 = 0;
  var t8 = 0;
  var t9 = 0;
  var t10 = 0;
  var t11 = 0;
  var t12 = 0;
  var t13 = 0;
  var t14 = 0;
  var t15 = 0;
  var carry = 0;
  var cur = 0;
  carry = 0;
  cur = a0 * b0 + t0 + carry;
  t0 = cur & _mask32;
  carry = cur >>> 32;
  cur = a0 * b1 + t1 + carry;
  t1 = cur & _mask32;
  carry = cur >>> 32;
  cur = a0 * b2 + t2 + carry;
  t2 = cur & _mask32;
  carry = cur >>> 32;
  cur = a0 * b3 + t3 + carry;
  t3 = cur & _mask32;
  carry = cur >>> 32;
  cur = a0 * b4 + t4 + carry;
  t4 = cur & _mask32;
  carry = cur >>> 32;
  cur = a0 * b5 + t5 + carry;
  t5 = cur & _mask32;
  carry = cur >>> 32;
  cur = a0 * b6 + t6 + carry;
  t6 = cur & _mask32;
  carry = cur >>> 32;
  cur = a0 * b7 + t7 + carry;
  t7 = cur & _mask32;
  carry = cur >>> 32;
  t8 = carry;
  carry = 0;
  cur = a1 * b0 + t1 + carry;
  t1 = cur & _mask32;
  carry = cur >>> 32;
  cur = a1 * b1 + t2 + carry;
  t2 = cur & _mask32;
  carry = cur >>> 32;
  cur = a1 * b2 + t3 + carry;
  t3 = cur & _mask32;
  carry = cur >>> 32;
  cur = a1 * b3 + t4 + carry;
  t4 = cur & _mask32;
  carry = cur >>> 32;
  cur = a1 * b4 + t5 + carry;
  t5 = cur & _mask32;
  carry = cur >>> 32;
  cur = a1 * b5 + t6 + carry;
  t6 = cur & _mask32;
  carry = cur >>> 32;
  cur = a1 * b6 + t7 + carry;
  t7 = cur & _mask32;
  carry = cur >>> 32;
  cur = a1 * b7 + t8 + carry;
  t8 = cur & _mask32;
  carry = cur >>> 32;
  t9 = carry;
  carry = 0;
  cur = a2 * b0 + t2 + carry;
  t2 = cur & _mask32;
  carry = cur >>> 32;
  cur = a2 * b1 + t3 + carry;
  t3 = cur & _mask32;
  carry = cur >>> 32;
  cur = a2 * b2 + t4 + carry;
  t4 = cur & _mask32;
  carry = cur >>> 32;
  cur = a2 * b3 + t5 + carry;
  t5 = cur & _mask32;
  carry = cur >>> 32;
  cur = a2 * b4 + t6 + carry;
  t6 = cur & _mask32;
  carry = cur >>> 32;
  cur = a2 * b5 + t7 + carry;
  t7 = cur & _mask32;
  carry = cur >>> 32;
  cur = a2 * b6 + t8 + carry;
  t8 = cur & _mask32;
  carry = cur >>> 32;
  cur = a2 * b7 + t9 + carry;
  t9 = cur & _mask32;
  carry = cur >>> 32;
  t10 = carry;
  carry = 0;
  cur = a3 * b0 + t3 + carry;
  t3 = cur & _mask32;
  carry = cur >>> 32;
  cur = a3 * b1 + t4 + carry;
  t4 = cur & _mask32;
  carry = cur >>> 32;
  cur = a3 * b2 + t5 + carry;
  t5 = cur & _mask32;
  carry = cur >>> 32;
  cur = a3 * b3 + t6 + carry;
  t6 = cur & _mask32;
  carry = cur >>> 32;
  cur = a3 * b4 + t7 + carry;
  t7 = cur & _mask32;
  carry = cur >>> 32;
  cur = a3 * b5 + t8 + carry;
  t8 = cur & _mask32;
  carry = cur >>> 32;
  cur = a3 * b6 + t9 + carry;
  t9 = cur & _mask32;
  carry = cur >>> 32;
  cur = a3 * b7 + t10 + carry;
  t10 = cur & _mask32;
  carry = cur >>> 32;
  t11 = carry;
  carry = 0;
  cur = a4 * b0 + t4 + carry;
  t4 = cur & _mask32;
  carry = cur >>> 32;
  cur = a4 * b1 + t5 + carry;
  t5 = cur & _mask32;
  carry = cur >>> 32;
  cur = a4 * b2 + t6 + carry;
  t6 = cur & _mask32;
  carry = cur >>> 32;
  cur = a4 * b3 + t7 + carry;
  t7 = cur & _mask32;
  carry = cur >>> 32;
  cur = a4 * b4 + t8 + carry;
  t8 = cur & _mask32;
  carry = cur >>> 32;
  cur = a4 * b5 + t9 + carry;
  t9 = cur & _mask32;
  carry = cur >>> 32;
  cur = a4 * b6 + t10 + carry;
  t10 = cur & _mask32;
  carry = cur >>> 32;
  cur = a4 * b7 + t11 + carry;
  t11 = cur & _mask32;
  carry = cur >>> 32;
  t12 = carry;
  carry = 0;
  cur = a5 * b0 + t5 + carry;
  t5 = cur & _mask32;
  carry = cur >>> 32;
  cur = a5 * b1 + t6 + carry;
  t6 = cur & _mask32;
  carry = cur >>> 32;
  cur = a5 * b2 + t7 + carry;
  t7 = cur & _mask32;
  carry = cur >>> 32;
  cur = a5 * b3 + t8 + carry;
  t8 = cur & _mask32;
  carry = cur >>> 32;
  cur = a5 * b4 + t9 + carry;
  t9 = cur & _mask32;
  carry = cur >>> 32;
  cur = a5 * b5 + t10 + carry;
  t10 = cur & _mask32;
  carry = cur >>> 32;
  cur = a5 * b6 + t11 + carry;
  t11 = cur & _mask32;
  carry = cur >>> 32;
  cur = a5 * b7 + t12 + carry;
  t12 = cur & _mask32;
  carry = cur >>> 32;
  t13 = carry;
  carry = 0;
  cur = a6 * b0 + t6 + carry;
  t6 = cur & _mask32;
  carry = cur >>> 32;
  cur = a6 * b1 + t7 + carry;
  t7 = cur & _mask32;
  carry = cur >>> 32;
  cur = a6 * b2 + t8 + carry;
  t8 = cur & _mask32;
  carry = cur >>> 32;
  cur = a6 * b3 + t9 + carry;
  t9 = cur & _mask32;
  carry = cur >>> 32;
  cur = a6 * b4 + t10 + carry;
  t10 = cur & _mask32;
  carry = cur >>> 32;
  cur = a6 * b5 + t11 + carry;
  t11 = cur & _mask32;
  carry = cur >>> 32;
  cur = a6 * b6 + t12 + carry;
  t12 = cur & _mask32;
  carry = cur >>> 32;
  cur = a6 * b7 + t13 + carry;
  t13 = cur & _mask32;
  carry = cur >>> 32;
  t14 = carry;
  carry = 0;
  cur = a7 * b0 + t7 + carry;
  t7 = cur & _mask32;
  carry = cur >>> 32;
  cur = a7 * b1 + t8 + carry;
  t8 = cur & _mask32;
  carry = cur >>> 32;
  cur = a7 * b2 + t9 + carry;
  t9 = cur & _mask32;
  carry = cur >>> 32;
  cur = a7 * b3 + t10 + carry;
  t10 = cur & _mask32;
  carry = cur >>> 32;
  cur = a7 * b4 + t11 + carry;
  t11 = cur & _mask32;
  carry = cur >>> 32;
  cur = a7 * b5 + t12 + carry;
  t12 = cur & _mask32;
  carry = cur >>> 32;
  cur = a7 * b6 + t13 + carry;
  t13 = cur & _mask32;
  carry = cur >>> 32;
  cur = a7 * b7 + t14 + carry;
  t14 = cur & _mask32;
  carry = cur >>> 32;
  t15 = carry;
  // Fold the high half: limb 8+k counts
  // t[8+k] * (2^32 + 977) at position k.
  var c = 0;
  cur = t0 + t8 * 977 + c;
  t0 = cur & _mask32;
  c = cur >>> 32;
  cur = t1 + t9 * 977 + c + t8;
  t1 = cur & _mask32;
  c = cur >>> 32;
  cur = t2 + t10 * 977 + c + t9;
  t2 = cur & _mask32;
  c = cur >>> 32;
  cur = t3 + t11 * 977 + c + t10;
  t3 = cur & _mask32;
  c = cur >>> 32;
  cur = t4 + t12 * 977 + c + t11;
  t4 = cur & _mask32;
  c = cur >>> 32;
  cur = t5 + t13 * 977 + c + t12;
  t5 = cur & _mask32;
  c = cur >>> 32;
  cur = t6 + t14 * 977 + c + t13;
  t6 = cur & _mask32;
  c = cur >>> 32;
  cur = t7 + t15 * 977 + c + t14;
  t7 = cur & _mask32;
  c = cur >>> 32;
  // Excess above 2^256 folds once more the same way.
  final excess = c + t15;
  cur = t0 + excess * 977;
  t0 = cur & _mask32;
  c = cur >>> 32;
  cur = t1 + c + excess;
  t1 = cur & _mask32;
  c = cur >>> 32;
  cur = t2 + c;
  t2 = cur & _mask32;
  c = cur >>> 32;
  cur = t3 + c;
  t3 = cur & _mask32;
  c = cur >>> 32;
  cur = t4 + c;
  t4 = cur & _mask32;
  c = cur >>> 32;
  cur = t5 + c;
  t5 = cur & _mask32;
  c = cur >>> 32;
  cur = t6 + c;
  t6 = cur & _mask32;
  c = cur >>> 32;
  cur = t7 + c;
  t7 = cur & _mask32;
  c = cur >>> 32;
  final r = Int64List(8);
  if (c == 0) {
    // Subtract p if reached: no borrow means t >= p.
    var borrow = 0;
    var v0 = t0 - 4294966319 - borrow;
    if (v0 < 0) {
      v0 += 0x100000000;
      borrow = 1;
    } else {
      borrow = 0;
    }
    var v1 = t1 - 4294967294 - borrow;
    if (v1 < 0) {
      v1 += 0x100000000;
      borrow = 1;
    } else {
      borrow = 0;
    }
    var v2 = t2 - 4294967295 - borrow;
    if (v2 < 0) {
      v2 += 0x100000000;
      borrow = 1;
    } else {
      borrow = 0;
    }
    var v3 = t3 - 4294967295 - borrow;
    if (v3 < 0) {
      v3 += 0x100000000;
      borrow = 1;
    } else {
      borrow = 0;
    }
    var v4 = t4 - 4294967295 - borrow;
    if (v4 < 0) {
      v4 += 0x100000000;
      borrow = 1;
    } else {
      borrow = 0;
    }
    var v5 = t5 - 4294967295 - borrow;
    if (v5 < 0) {
      v5 += 0x100000000;
      borrow = 1;
    } else {
      borrow = 0;
    }
    var v6 = t6 - 4294967295 - borrow;
    if (v6 < 0) {
      v6 += 0x100000000;
      borrow = 1;
    } else {
      borrow = 0;
    }
    var v7 = t7 - 4294967295 - borrow;
    if (v7 < 0) {
      v7 += 0x100000000;
      borrow = 1;
    } else {
      borrow = 0;
    }
    if (borrow == 0) {
      r[0] = v0;
      r[1] = v1;
      r[2] = v2;
      r[3] = v3;
      r[4] = v4;
      r[5] = v5;
      r[6] = v6;
      r[7] = v7;
      return r;
    }
    r[0] = t0;
    r[1] = t1;
    r[2] = t2;
    r[3] = t3;
    r[4] = t4;
    r[5] = t5;
    r[6] = t6;
    r[7] = t7;
    return r;
  }
  // Carry out of 2^256: t + 2^256 - p = t + 2^32 + 977.
  cur = t0 + 977;
  t0 = cur & _mask32;
  c = cur >>> 32;
  cur = t1 + 1 + c;
  t1 = cur & _mask32;
  c = cur >>> 32;
  cur = t2 + c;
  t2 = cur & _mask32;
  c = cur >>> 32;
  cur = t3 + c;
  t3 = cur & _mask32;
  c = cur >>> 32;
  cur = t4 + c;
  t4 = cur & _mask32;
  c = cur >>> 32;
  cur = t5 + c;
  t5 = cur & _mask32;
  c = cur >>> 32;
  cur = t6 + c;
  t6 = cur & _mask32;
  c = cur >>> 32;
  cur = t7 + c;
  t7 = cur & _mask32;
  c = cur >>> 32;
  r[0] = t0;
  r[1] = t1;
  r[2] = t2;
  r[3] = t3;
  r[4] = t4;
  r[5] = t5;
  r[6] = t6;
  r[7] = t7;
  return r;
}

/// `a * a mod p`.
Fe feSqr(Fe a) => feMul(a, a);

/// `a^e mod p` by square-and-multiply over the bits of
/// [e] (the inverse and square-root exponents of
/// liftX/batch inversion; a few hundred multiplies,
/// once per verification at most).
Fe fePow(Fe a, BigInt e) {
  var result = feOne;
  var base = a;
  var exp = e;
  while (exp > BigInt.zero) {
    if (exp.isOdd) result = feMul(result, base);
    exp >>= 1;
    if (exp > BigInt.zero) base = feSqr(base);
  }
  return result;
}

/// `1 / a mod p` (Fermat: a^(p-2)); a must be non-zero.
Fe feInv(Fe a) => fePow(a, _pMinus2);

final _pMinus2 = BigInt.parse(
    'FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2D',
    radix: 16);
