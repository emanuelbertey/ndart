/// The secp256k1 curve: constants and point arithmetic.
/// Coordinates are field elements in fixed 8x32-bit
/// limbs (field.dart); scalars stay [BigInt] at the
/// boundary, so the public point type is unchanged.
/// This is the arithmetic BIP-340 signing and
/// verification (NIP-01) stand on: Jacobian coordinates,
/// wNAF-4 scalar multiplication, the GLV endomorphism
/// for non-generator points and a precomputed table
/// for the generator.
library;

import 'dart:typed_data';

import 'field.dart';

/// The field prime: coordinates live modulo [p], where
/// p = 2^256 - 2^32 - 977.
final p = BigInt.parse(
  'FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F',
  radix: 16,
);

/// The group order: scalars live modulo [n], so multiplying
/// any point by [n] gives the point at infinity.
final n = BigInt.parse(
  'FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141',
  radix: 16,
);

/// The generator point G: a public key is the private scalar
/// times [generator].
final generator = (
  BigInt.parse(
    '79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798',
    radix: 16,
  ),
  BigInt.parse(
    '483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8',
    radix: 16,
  ),
);

/// An affine curve point (x, y), or null for the point at
/// infinity (the group identity).
typedef Point = (BigInt, BigInt)?;

/// Affine and Jacobian points over field limbs, the
/// internal form; infinity is a zero Z.
typedef _Affine = (Fe, Fe);
typedef _Jacobian = (Fe, Fe, Fe);

final _generatorFe = (feFromBig(generator.$1), feFromBig(generator.$2));
final _infinity = (feZero, feOne, feZero);

Fe _twice(Fe a) => feAdd(a, a);
Fe _fourTimes(Fe a) => _twice(_twice(a));

/// Adds two affine points; null is the identity, and a
/// point plus its opposite is null. This plain affine
/// form (one modular inverse per addition) is for
/// occasional additions; scalar multiplication uses
/// Jacobian coordinates instead.
Point add(Point a, Point b) {
  if (!_useLimbs) return _addBig(a, b);
  if (a == null) return b;
  if (b == null) return a;
  final (x1, y1) = (feFromBig(a.$1), feFromBig(a.$2));
  final (x2, y2) = (feFromBig(b.$1), feFromBig(b.$2));
  if (feEquals(x1, x2) && feIsZero(feAdd(y1, y2))) return null;
  final Fe lambda;
  if (feEquals(x1, x2) && feEquals(y1, y2)) {
    lambda = feMul(feAdd(_twice(feSqr(x1)), feSqr(x1)), feInv(_twice(y1)));
  } else {
    lambda = feMul(feSub(y2, y1), feInv(feSub(x2, x1)));
  }
  final x3 = feSub(feSub(feSqr(lambda), x1), x2);
  final y3 = feSub(feMul(lambda, feSub(x1, x3)), y1);
  return (feToBig(x3), feToBig(y3));
}

/// Scalar multiplication `k` times [point], in Jacobian
/// coordinates (x = X/Z^2, y = Y/Z^3) so doubling and
/// adding need no modular inverse; only the final
/// conversion back to affine inverts once. The scalar
/// splits by GLV into two signed halves that run in
/// wNAF with window 4 (digits plus/minus 1, 3, 5, 7)
/// over one shared doubling chain. When [point] is
/// [generator], a precomputed table answers with 32
/// mixed additions and no doublings at all. The scalar
/// is reduced modulo [n]; a null point or a zero scalar
/// gives null.
Point multiply(BigInt k, Point point) {
  if (!_useLimbs) return _multiplyBig(k, point);
  if (point == null) return null;
  final scalar = k % n;
  if (scalar == BigInt.zero) return null;
  final result = point == generator
      ? _generatorJacobian(scalar)
      : _multiplyJacobian(scalar, (feFromBig(point.$1), feFromBig(point.$2)));
  return _toAffine(result);
}

/// GLV endomorphism of secp256k1: `phi(x, y) = (beta * x, y)`
/// equals `lambda * (x, y)` for every point, with beta the
/// primitive cube root of unity modulo [p] and lambda the
/// matching root of `x^2 + x + 1` modulo [n]. Both were
/// derived and checked numerically (beta^3 = 1 mod p,
/// phi(G) = lambda * G) before being written here.
final _beta = feFromBig(
  BigInt.parse(
    '851695d49a83f8ef919bb86153cbcb16630fb68aed0a766a3ec693d68e6afa40',
    radix: 16,
  ),
);

/// Short basis of the lattice `{(a, b) : a + b * lambda = 0
/// mod n}`, by Gauss reduction of `(n, 0)` and `(-lambda, 1)`;
/// its determinant is `-n`. With it any scalar splits as
/// `k = k1 + k2 * lambda (mod n)` with `|k1|, |k2|` of at
/// most 128 bits (checked over random scalars and the
/// edges), so `k * P = k1 * P + k2 * phi(P)` shares one
/// doubling chain of ~128 steps instead of 256. This is the
/// dominant cost of verifying a signature: measured before/
/// after in alternating rounds, `multiply(e, P)` went from
/// ~972 to ~650 us and `verifySignature` from ~1,241 to
/// ~944 us, same results (curve_test.dart checks GLV
/// against the generator table).
final _a1 = -BigInt.parse('e4437ed6010e88286f547fa90abfe4c3', radix: 16);
final _b1 = BigInt.parse('3086d221a7d46bcde86c90e49284eb15', radix: 16);
final _a2 = BigInt.parse('3086d221a7d46bcde86c90e49284eb15', radix: 16);
final _b2 = BigInt.parse('114ca50f7a8e2f3f657c1108d9d44cfd8', radix: 16);

/// `a / b` rounded to nearest, `b > 0`; ties go either way,
/// the split only needs the nearest lattice point.
BigInt _roundDiv(BigInt a, BigInt b) {
  final half = b ~/ BigInt.two;
  return a >= BigInt.zero ? (a + half) ~/ b : -((-a + half) ~/ b);
}

/// Splits [k] (already reduced modulo [n]) into signed
/// halves `k1, k2` of at most 128 bits with
/// `k1 + k2 * lambda = k (mod n)`: the coordinates of
/// `(k, 0)` in the lattice basis, rounded (the determinant
/// is `-n`, hence the signs), leave that remainder.
(BigInt, BigInt) _splitScalar(BigInt k) {
  final c1 = -_roundDiv(_b2 * k, n);
  final c2 = _roundDiv(_b1 * k, n);
  return (k - c1 * _a1 - c2 * _a2, -c1 * _b1 - c2 * _b2);
}

/// wNAF-4 digits of a signed half-scalar: digits of the
/// absolute value, negated when [k] is negative (a negative
/// digit adds the opposite multiple, see [_addDigit]).
List<int> _nafSigned(BigInt k) {
  if (k >= BigInt.zero) return _naf(k);
  return [for (final d in _naf(-k)) -d];
}

/// `scalar` times the point in Jacobian coordinates, GLV:
/// the scalar splits into two signed 128-bit halves and
/// `k1 * P + k2 * phi(P)` runs in wNAF-4 over one shared
/// doubling chain. The odd multiples of `phi(P)` are `phi`
/// of the odd multiples of `P` (same y, x scaled by beta),
/// so the second table costs four multiplies, not a second
/// build. The scalar arrives already reduced and non-zero.
_Jacobian _multiplyJacobian(BigInt scalar, _Affine point) {
  final (k1, k2) = _splitScalar(scalar);
  final digits1 = _nafSigned(k1);
  final digits2 = _nafSigned(k2);
  final oddMultiples = _oddMultiples(point);
  final oddPhi = [for (final m in oddMultiples) (feMul(_beta, m.$1), m.$2)];
  final length = digits1.length > digits2.length
      ? digits1.length
      : digits2.length;
  var result = _infinity;
  for (var i = length - 1; i >= 0; i--) {
    result = _double(result);
    if (i < digits1.length) {
      result = _addDigit(result, oddMultiples, digits1[i]);
    }
    if (i < digits2.length) {
      result = _addDigit(result, oddPhi, digits2[i]);
    }
  }
  return result;
}

/// Precomputed multiples of the generator, 8-bit windows:
/// entry i, j - 1 is j times 256^i times G, in affine form,
/// for i in 0..31 and j in 1..255. With it, k times G is 32
/// mixed additions and no doublings. Built once per isolate
/// on first use, one batch inversion per window.
final _generatorTable = _buildGeneratorTable();

List<List<_Affine>> _buildGeneratorTable() {
  final table = <List<_Affine>>[];
  var base = _generatorFe;
  for (var window = 0; window < 32; window++) {
    final jacobians = <_Jacobian>[];
    var current = (base.$1, base.$2, feOne);
    jacobians.add(current);
    for (var j = 2; j <= 256; j++) {
      current = _addAffine(current, base);
      jacobians.add(current);
    }
    final affines = _toAffines(jacobians);
    table.add(affines.sublist(0, 255));
    base = affines[255];
  }
  return table;
}

/// k times G in Jacobian coordinates from the 8-bit window
/// table: one scalar byte per window, adding the precomputed
/// multiple. The scalar arrives reduced modulo [n], non-zero.
_Jacobian _generatorJacobian(BigInt scalar) {
  final bytes = toBytes(scalar);
  var result = _infinity;
  for (var window = 0; window < 32; window++) {
    final byte = bytes[31 - window];
    if (byte != 0) {
      result = _addAffine(result, _generatorTable[window][byte - 1]);
    }
  }
  return result;
}

/// k1 times p1 plus k2 times p2, as BIP-340 verification
/// needs (s times G minus e times P). If one point is the
/// generator, its part comes from the precomputed table and
/// the other runs in wNAF-4; otherwise Shamir's trick shares
/// one doubling chain between both scalars.
Point multiplyAndAdd(BigInt k1, Point p1, BigInt k2, Point p2) {
  if (!_useLimbs) return _multiplyAndAddBig(k1, p1, k2, p2);
  if (p1 == null) return multiply(k2, p2);
  if (p2 == null) return multiply(k1, p1);
  final e1 = k1 % n;
  final e2 = k2 % n;
  if (e1 == BigInt.zero) return multiply(e2, p2);
  if (e2 == BigInt.zero) return multiply(e1, p1);
  if (p1 == generator || p2 == generator) {
    final g = _generatorJacobian(p1 == generator ? e1 : e2);
    final other = p1 == generator ? p2 : p1;
    final q = _multiplyJacobian(p1 == generator ? e2 : e1, (
      feFromBig(other.$1),
      feFromBig(other.$2),
    ));
    return _toAffine(_addJacobians(g, q));
  }
  final d1 = _naf(e1);
  final d2 = _naf(e2);
  final oddMultiples1 = _oddMultiples((feFromBig(p1.$1), feFromBig(p1.$2)));
  final oddMultiples2 = _oddMultiples((feFromBig(p2.$1), feFromBig(p2.$2)));
  final length = d1.length > d2.length ? d1.length : d2.length;
  var result = _infinity;
  for (var i = length - 1; i >= 0; i--) {
    result = _double(result);
    if (i < d1.length) result = _addDigit(result, oddMultiples1, d1[i]);
    if (i < d2.length) result = _addDigit(result, oddMultiples2, d2[i]);
  }
  return _toAffine(result);
}

/// The table 1, 3, 5, 7 times the point, in affine form,
/// built per call with one batch inversion: caching it per
/// point measured slower than rebuilding it.
List<_Affine> _oddMultiples(_Affine point) {
  final twoP = _double((point.$1, point.$2, feOne));
  final threeP = _addAffine(twoP, point);
  // 5P and 7P add the Jacobian 2P instead of its affine
  // form: converting 2P alone cost a second modular
  // inverse per table, while the two general additions
  // cost only a few multiplies more than the mixed ones.
  // One batch inversion remains.
  final fiveP = _addJacobians(threeP, twoP);
  final sevenP = _addJacobians(fiveP, twoP);
  return [
    point,
    ..._toAffines([threeP, fiveP, sevenP]),
  ];
}

/// Several Jacobian points to affine with a single modular
/// inverse (batch inversion: prefix products of the Z
/// coordinates, then a backward pass).
List<_Affine> _toAffines(List<_Jacobian> points) {
  final prefixes = <Fe>[];
  var product = feOne;
  for (final point in points) {
    product = feMul(product, point.$3);
    prefixes.add(product);
  }
  var inverse = feInv(product);
  final output = List<_Affine>.filled(points.length, (feZero, feZero));
  for (var i = points.length - 1; i >= 0; i--) {
    final zInv = i == 0 ? inverse : feMul(inverse, prefixes[i - 1]);
    inverse = feMul(inverse, points[i].$3);
    final zInv2 = feSqr(zInv);
    output[i] = (
      feMul(points[i].$1, zInv2),
      feMul(feMul(points[i].$2, zInv2), zInv),
    );
  }
  return output;
}

/// Adds the multiple a wNAF digit names; a negative digit
/// adds the opposite point, which in affine form is
/// negating its y.
_Jacobian _addDigit(_Jacobian point, List<_Affine> oddMultiples, int digit) {
  if (digit == 0) return point;
  final multiple = oddMultiples[(digit.abs() - 1) ~/ 2];
  return _addAffine(
    point,
    digit > 0 ? multiple : (multiple.$1, feNeg(multiple.$2)),
  );
}

/// One Jacobian point back to affine (BigInt boundary);
/// a zero Z is the point at infinity, returned as null.
Point _toAffine(_Jacobian point) {
  if (feIsZero(point.$3)) return null;
  final zInv = feInv(point.$3);
  final zInv2 = feSqr(zInv);
  return (
    feToBig(feMul(point.$1, zInv2)),
    feToBig(feMul(feMul(point.$2, zInv2), zInv)),
  );
}

/// Jacobian doubling for a = 0 (secp256k1). Inputs are
/// reduced field elements.
_Jacobian _double(_Jacobian point) {
  final (x, y, z) = point;
  if (feIsZero(z) || feIsZero(y)) return _infinity;
  final a = feSqr(x);
  final b = feSqr(y);
  final c = feSqr(b);
  final d = _fourTimes(feMul(x, b));
  final e = feAdd(_twice(a), a);
  final f = feSqr(e);
  final x3 = feSub(f, _twice(d));
  final y3 = feSub(feMul(e, feSub(d, x3)), _twice(_fourTimes(c)));
  final z3 = _twice(feMul(y, z));
  return (x3, y3, z3);
}

/// Mixed addition: a Jacobian point plus an affine one,
/// with no inversion.
_Jacobian _addAffine(_Jacobian point, _Affine other) {
  final (x, y, z) = point;
  if (feIsZero(z)) return (other.$1, other.$2, feOne);
  final z2 = feSqr(z);
  final u2 = feMul(other.$1, z2);
  final s2 = feMul(feMul(other.$2, z), z2);
  final h = feSub(u2, x);
  if (feIsZero(h)) {
    // Same x: either the same point (double it) or its
    // opposite (infinity).
    if (!feEquals(s2, y)) return _infinity;
    return _double(point);
  }
  final hh = feSqr(h);
  final i = _fourTimes(hh);
  final j = feMul(h, i);
  final r = _twice(feSub(s2, y));
  final v = feMul(x, i);
  final x3 = feSub(feSub(feSqr(r), j), _twice(v));
  final y3 = feSub(feMul(r, feSub(v, x3)), _twice(feMul(y, j)));
  final z3 = _twice(feMul(z, h));
  return (x3, y3, z3);
}

/// Addition of two Jacobian points, to join the generator
/// table's part with the other point's in
/// [multiplyAndAdd].
_Jacobian _addJacobians(_Jacobian p1, _Jacobian p2) {
  final (x1, y1, z1) = p1;
  final (x2, y2, z2) = p2;
  if (feIsZero(z1)) return p2;
  if (feIsZero(z2)) return p1;
  final z1z1 = feSqr(z1);
  final z2z2 = feSqr(z2);
  final u1 = feMul(x1, z2z2);
  final u2 = feMul(x2, z1z1);
  final s1 = feMul(feMul(y1, z2), z2z2);
  final s2 = feMul(feMul(y2, z1), z1z1);
  final h = feSub(u2, u1);
  if (feIsZero(h)) {
    if (!feEquals(s1, s2)) return _infinity;
    return _double(p1);
  }
  final i = _fourTimes(feSqr(h));
  final j = feMul(h, i);
  final r = _twice(feSub(s2, s1));
  final v = feMul(u1, i);
  final x3 = feSub(feSub(feSqr(r), j), _twice(v));
  final y3 = feSub(feMul(r, feSub(v, x3)), _twice(feMul(s1, j)));
  final z3 = _twice(feMul(feMul(z1, z2), h));
  return (x3, y3, z3);
}

/// The table 1, 3, 5, 7 times the point, in affine form.
/// The generator's is cached; a public key's is built per
/// call with one batch inversion, because caching it per
/// point measured slower than rebuilding it.
List<(BigInt, BigInt)> _oddMultiplesOfBig((BigInt, BigInt) point) =>
    point == generator ? _generatorOddMultiplesBig : _oddMultiplesBig(point);

final _generatorOddMultiplesBig = _oddMultiplesBig(generator);

List<(BigInt, BigInt)> _oddMultiplesBig((BigInt, BigInt) point) {
  final twoP = _doubleBig(point.$1, point.$2, BigInt.one);
  final threeP = _addAffineBig(twoP.$1, twoP.$2, twoP.$3, point);
  // 5P and 7P add the Jacobian 2P instead of its affine form:
  // converting 2P alone cost a second modular inverse per
  // table (measured ~20 us, on every verification), while the
  // two general additions cost only a few reductions more
  // than the mixed ones. One batch inversion remains.
  final fiveP = _addJacobiansBig(
    threeP.$1,
    threeP.$2,
    threeP.$3,
    twoP.$1,
    twoP.$2,
    twoP.$3,
  );
  final sevenP = _addJacobiansBig(
    fiveP.$1,
    fiveP.$2,
    fiveP.$3,
    twoP.$1,
    twoP.$2,
    twoP.$3,
  );
  return [
    point,
    ..._toAffinesBig([threeP, fiveP, sevenP]),
  ];
}

/// Several Jacobian points to affine with a single modular
/// inverse (batch inversion: prefix products of the Z
/// coordinates, then a backward pass).
List<(BigInt, BigInt)> _toAffinesBig(List<(BigInt, BigInt, BigInt)> points) {
  final prefixes = <BigInt>[];
  var product = BigInt.one;
  for (final point in points) {
    product = _reduceBig(product * point.$3);
    prefixes.add(product);
  }
  var inverse = product.modInverse(p);
  final output = List<(BigInt, BigInt)>.filled(points.length, (
    BigInt.zero,
    BigInt.zero,
  ));
  for (var i = points.length - 1; i >= 0; i--) {
    final zInv = i == 0 ? inverse : _reduceBig(inverse * prefixes[i - 1]);
    inverse = _reduceBig(inverse * points[i].$3);
    final zInv2 = _reduceBig(zInv * zInv);
    output[i] = (
      _reduceBig(points[i].$1 * zInv2),
      _reduceBig(_reduceBig(points[i].$2 * zInv2) * zInv),
    );
  }
  return output;
}

/// Adds the multiple a wNAF digit names; a negative digit
/// adds the opposite point, which in affine form is negating
/// its y.
(BigInt, BigInt, BigInt) _addDigitBig(
  BigInt x,
  BigInt y,
  BigInt z,
  List<(BigInt, BigInt)> oddMultiples,
  int digit,
) {
  if (digit == 0) return (x, y, z);
  final point = oddMultiples[(digit.abs() - 1) ~/ 2];
  return _addAffineBig(x, y, z, digit > 0 ? point : (point.$1, p - point.$2));
}

/// One Jacobian point back to affine; a zero Z is the point
/// at infinity, returned as null.
Point _toAffineBig(BigInt x, BigInt y, BigInt z) {
  if (z == BigInt.zero) return null;
  final zInv = z.modInverse(p);
  final zInv2 = _reduceBig(zInv * zInv);
  return (_reduceBig(x * zInv2), _reduceBig(_reduceBig(y * zInv2) * zInv));
}

/// Multiples of [p] the Jacobian formulas add back to keep
/// coordinates in range, precomputed once: computing them
/// per call was a small-constant multiplication each time.
/// For the same reason the formulas below scale by 2, 4 and
/// 8 with shifts instead of multiplying: a BigInt multiply
/// by a small constant measured ~0.03-0.04 us more than the
/// shift, and a verification runs ~900 of them across its
/// 128 doublings and ~83 additions.
final _twoPBig = BigInt.two * p;
final _threePBig = BigInt.from(3) * p;

/// Jacobian doubling for a = 0 (secp256k1), with as few
/// reductions modulo [p] as possible: they dominate the
/// cost (128 doublings per GLV multiplication). Inputs
/// have x, y and z in [0, p). The lazy reductions here and
/// in [_addAffineBig] (terms left unreduced where the outer
/// [_reduceBig] already covers them) measured, before/after
/// in alternating AOT rounds of the signature bench,
/// `verifySignature` ~961 to ~873 us and `multiply(e, P)`
/// ~740 to ~698 us, same results.
(BigInt, BigInt, BigInt) _doubleBig(BigInt x, BigInt y, BigInt z) {
  if (z == BigInt.zero || y == BigInt.zero) {
    return (BigInt.zero, BigInt.one, BigInt.zero);
  }
  final a = _reduceBig(x * x);
  final b = _reduceBig(y * y);
  // c stays unreduced: it only feeds y3 below, whose outer
  // _reduceBig covers the whole expression (e * (d - x3) is in
  // (-3p^2, 3p^2) and 8c in [0, 8p^2), so the difference is
  // inside _reduceBig's |x| < 16p^2 domain). One reduction saved
  // per doubling, 128 per GLV multiplication.
  final c = b * b;
  var d = _reduceBig(x * b) << 2;
  if (d >= p) d -= p;
  if (d >= p) d -= p;
  if (d >= p) d -= p;
  final e = (a << 1) + a;
  final f = _reduceBig(e * e);
  var x3 = f - (d << 1);
  if (x3 < BigInt.zero) x3 += _twoPBig;
  if (x3 >= p) x3 -= p;
  final y3 = _reduceBig(e * (d - x3) - (c << 3));
  var z3 = _reduceBig(y * z) << 1;
  if (z3 >= p) z3 -= p;
  return (x3, y3, z3);
}

/// Mixed addition: a Jacobian point plus an affine one, with
/// no inversion and the same saved reductions as doubling.
(BigInt, BigInt, BigInt) _addAffineBig(
  BigInt x,
  BigInt y,
  BigInt z,
  (BigInt, BigInt) other,
) {
  if (z == BigInt.zero) return (other.$1, other.$2, BigInt.one);
  final z2 = _reduceBig(z * z);
  final u2 = _reduceBig(other.$1 * z2);
  final s2 = _reduceBig(_reduceBig(other.$2 * z) * z2);
  var h = u2 - x;
  if (h < BigInt.zero) h += p;
  if (h == BigInt.zero) {
    // Same x: either the same point (double it) or its opposite (infinity).
    if (s2 != y) return (BigInt.zero, BigInt.one, BigInt.zero);
    return _doubleBig(x, y, z);
  }
  final hh = _reduceBig(h * h);
  final i = hh << 2;
  final j = _reduceBig(h * i);
  final r = (s2 - y) << 1;
  final v = _reduceBig(x * i);
  var x3 = _reduceBig(r * r) - j - (v << 1);
  if (x3 < BigInt.zero) x3 += _threePBig;
  if (x3 >= p) x3 -= p;
  if (x3 >= p) x3 -= p;
  // No inner _reduceBig on y * j: r * (v - x3) is in
  // (-2p^2, 2p^2) and 2yj in [0, 2p^2), so the outer
  // _reduceBig's |x| < 16p^2 domain covers the difference.
  final y3 = _reduceBig(r * (v - x3) - ((y * j) << 1));
  var z3 = _reduceBig(z * h) << 1;
  if (z3 >= p) z3 -= p;
  return (x3, y3, z3);
}

/// Addition of two Jacobian points, to join the generator
/// table's part with the other point's in
/// [multiplyAndAdd].
(BigInt, BigInt, BigInt) _addJacobiansBig(
  BigInt x1,
  BigInt y1,
  BigInt z1,
  BigInt x2,
  BigInt y2,
  BigInt z2,
) {
  if (z1 == BigInt.zero) return (x2, y2, z2);
  if (z2 == BigInt.zero) return (x1, y1, z1);
  final z1z1 = _reduceBig(z1 * z1);
  final z2z2 = _reduceBig(z2 * z2);
  final u1 = _reduceBig(x1 * z2z2);
  final u2 = _reduceBig(x2 * z1z1);
  final s1 = _reduceBig(_reduceBig(y1 * z2) * z2z2);
  final s2 = _reduceBig(_reduceBig(y2 * z1) * z1z1);
  var h = u2 - u1;
  if (h < BigInt.zero) h += p;
  if (h == BigInt.zero) {
    if (s1 != s2) return (BigInt.zero, BigInt.one, BigInt.zero);
    return _doubleBig(x1, y1, z1);
  }
  final i = _reduceBig(h * h) << 2;
  final j = _reduceBig(h * i);
  final r = (s2 - s1) << 1;
  final v = _reduceBig(u1 * i);
  var x3 = _reduceBig(r * r) - j - (v << 1);
  if (x3 < BigInt.zero) x3 += _threePBig;
  if (x3 >= p) x3 -= p;
  if (x3 >= p) x3 -= p;
  // Same saved inner reduction as _addAffineBig.
  final y3 = _reduceBig(r * (v - x3) - ((s1 * j) << 1));
  var z3 = _reduceBig(_reduceBig(z1 * z2) * h) << 1;
  if (z3 >= p) z3 -= p;
  return (x3, y3, z3);
}

/// Lifts an x coordinate to the point with even y, as
/// BIP-340 x-only public keys require; null when x is not
/// on the curve (or not below [p]).
Point _liftXBig(BigInt x) {
  if (x >= p) return null;
  final y2 = (x.modPow(BigInt.from(3), p) + BigInt.from(7)) % p;
  var y = y2.modPow((p + BigInt.one) ~/ BigInt.from(4), p);
  if (_reduceBig(y * y) != y2) return null;
  if (y.isOdd) y = p - y;
  return (x, y);
}

/// Lifts an x coordinate to the point with even y, as
/// BIP-340 x-only public keys require; null when x is not
/// on the curve (or not below [p]).
Point liftX(BigInt x) {
  if (!_useLimbs) return _liftXBig(x);
  if (x >= p) return null;
  final fx = feFromBig(x);
  final y2 = feAdd(feMul(feSqr(fx), fx), feFromBig(BigInt.from(7)));
  var y = fePow(y2, (p + BigInt.one) ~/ BigInt.from(4));
  if (!feEquals(feSqr(y), y2)) return null;
  if (y[0].isOdd) y = feNeg(y);
  return (x, feToBig(y));
}

/// The wNAF-4 digits of k (positive), least significant
/// first: odd digits in plus/minus 1..7 with at least three
/// zeros after each non-zero digit. Computed on 32-bit int
/// limbs, because shifting a [BigInt] bit by bit allocated
/// 256 of them per multiplication.
List<int> _naf(BigInt k) {
  final bytes = toBytes(k);
  // 9 limbs: the wNAF digit can land on bit 256.
  final limbs = List<int>.filled(9, 0);
  for (var i = 0; i < 8; i++) {
    final b = 28 - 4 * i;
    limbs[i] =
        (bytes[b] << 24) |
        (bytes[b + 1] << 16) |
        (bytes[b + 2] << 8) |
        bytes[b + 3];
  }
  final digits = <int>[];
  var top = 8;
  while (top > 0 && limbs[top] == 0) {
    top--;
  }
  while (top > 0 || limbs[0] != 0) {
    if (limbs[0].isOdd) {
      var d = limbs[0] & 15;
      if (d >= 8) d -= 16;
      digits.add(d);
      limbs[0] -= d;
    } else {
      digits.add(0);
    }
    for (var i = 0; i < top; i++) {
      limbs[i] = (limbs[i] >> 1) | ((limbs[i + 1] & 1) << 31);
    }
    limbs[top] >>= 1;
    while (top > 0 && limbs[top] == 0) {
      top--;
    }
  }
  return digits;
}

/// Whether to run the limb arithmetic: only in AOT
/// product builds (`dart compile exe`, `dart install`,
/// the shipped relay), where it measured ~1.7x faster
/// per verification. Under the JIT (`dart run`,
/// `dart test`) the same unrolled limb code measured
/// ~250x slower per multiply than AOT (20 us against
/// 0.08 us; building the generator table took 10 s),
/// while BigInt is native code there, so JIT keeps the
/// BigInt path below. Both paths implement the same
/// formulas and the test suite exercises the BigInt
/// one; field_test.dart oracles the limbs directly and
/// the AOT bench verifies signatures end to end.
const _useLimbs = bool.fromEnvironment('dart.vm.product');

/// Reduction modulo [p] by pseudo-Mersenne folding: since
/// 2^256 is congruent to 2^32 + 977 (mod p), a product is
/// reduced by splitting it into 256-bit halves and folding
/// the high half back twice, instead of the division `% p`
/// does. This is the dominant cost of verifying a signature
/// (about 2,300 reductions per verification), so the fold is
/// measured to save roughly 8 percent of the CPU per
/// signature. Its domain is |x| below 16 p squared, which
/// covers every use here; outside it, use `% p`.
final _mask256Big = (BigInt.one << 256) - BigInt.one;
final _reductionConstantBig = (BigInt.one << 32) + BigInt.from(977);

BigInt _reduceBig(BigInt x) {
  if (x < BigInt.zero) {
    final r = _reduceBig(-x);
    return r == BigInt.zero ? r : p - r;
  }
  var r = (x & _mask256Big) + (x >> 256) * _reductionConstantBig;
  r = (r & _mask256Big) + (r >> 256) * _reductionConstantBig;
  if (r >= p) r -= p;
  return r;
}

/// Adds two affine points; null is the identity, and a point
/// plus its opposite is null. This plain affine form (one
/// modular inverse per addition) is for occasional additions;
/// scalar multiplication uses Jacobian coordinates instead.
Point _addBig(Point a, Point b) {
  if (a == null) return b;
  if (b == null) return a;
  final (x1, y1) = a;
  final (x2, y2) = b;
  if (x1 == x2 && (y1 + y2) % p == BigInt.zero) return null;
  final BigInt lambda;
  if (x1 == x2 && y1 == y2) {
    lambda = _reduceBig(
      _reduceBig(BigInt.from(3) * x1 * x1) * (BigInt.two * y1).modInverse(p),
    );
  } else {
    lambda = _reduceBig((y2 - y1) * (x2 - x1).modInverse(p));
  }
  final x3 = _reduceBig(lambda * lambda - x1 - x2);
  return (x3, _reduceBig(lambda * (x1 - x3) - y1));
}

/// Scalar multiplication `k` times [point], in Jacobian
/// coordinates (x = X/Z^2, y = Y/Z^3) so doubling and adding
/// need no modular inverse; only the final conversion back
/// to affine inverts once. The scalar splits by GLV into
/// two signed halves that run in wNAF with window 4 (digits
/// plus/minus 1, 3, 5, 7) over one shared doubling chain.
/// When
/// [point] is [generator], a precomputed table answers with
/// 32 mixed additions and no doublings at all. The scalar is
/// reduced modulo [n]; a null point or a zero scalar gives
/// null.
Point _multiplyBig(BigInt k, Point point) {
  if (point == null) return null;
  final scalar = k % n;
  if (scalar == BigInt.zero) return null;
  final (x, y, z) = point == generator
      ? _generatorJacobianBig(scalar)
      : _multiplyJacobianBig(scalar, point);
  return _toAffineBig(x, y, z);
}

/// GLV endomorphism of secp256k1: `phi(x, y) = (beta * x, y)`
/// equals `lambda * (x, y)` for every point, with beta the
/// primitive cube root of unity modulo [p] and lambda the
/// matching root of `x^2 + x + 1` modulo [n]. Both were
/// derived and checked numerically (beta^3 = 1 mod p,
/// phi(G) = lambda * G) before being written here.
final _betaBig = BigInt.parse(
  '851695d49a83f8ef919bb86153cbcb16630fb68aed0a766a3ec693d68e6afa40',
  radix: 16,
);

/// `scalar` times the point in Jacobian coordinates, GLV:
/// the scalar splits into two signed 128-bit halves and
/// `k1 * P + k2 * phi(P)` runs in wNAF-4 over one shared
/// doubling chain. The odd multiples of `phi(P)` are `phi`
/// of the odd multiples of `P` (same y, x scaled by beta),
/// so the second table costs four reductions, not a second
/// build. The scalar arrives already reduced and non-zero.
(BigInt, BigInt, BigInt) _multiplyJacobianBig(
  BigInt scalar,
  (BigInt, BigInt) point,
) {
  final (k1, k2) = _splitScalar(scalar);
  final digits1 = _nafSigned(k1);
  final digits2 = _nafSigned(k2);
  final oddMultiples = _oddMultiplesOfBig(point);
  final oddPhi = [
    for (final m in oddMultiples) (_reduceBig(_betaBig * m.$1), m.$2),
  ];
  final length = digits1.length > digits2.length
      ? digits1.length
      : digits2.length;
  var (x, y, z) = (BigInt.zero, BigInt.one, BigInt.zero);
  for (var i = length - 1; i >= 0; i--) {
    (x, y, z) = _doubleBig(x, y, z);
    if (i < digits1.length) {
      (x, y, z) = _addDigitBig(x, y, z, oddMultiples, digits1[i]);
    }
    if (i < digits2.length) {
      (x, y, z) = _addDigitBig(x, y, z, oddPhi, digits2[i]);
    }
  }
  return (x, y, z);
}

/// Precomputed multiples of the generator, 8-bit windows:
/// entry i, j - 1 is j times 256^i times G, in affine form,
/// for i in 0..31 and j in 1..255. With it, k times G is 32
/// mixed additions and no doublings. Built once per isolate
/// on first use, one batch inversion per window.
final _generatorTableBig = _buildGeneratorTableBig();

List<List<(BigInt, BigInt)>> _buildGeneratorTableBig() {
  final table = <List<(BigInt, BigInt)>>[];
  var base = generator;
  for (var window = 0; window < 32; window++) {
    final jacobians = <(BigInt, BigInt, BigInt)>[];
    var (x, y, z) = (base.$1, base.$2, BigInt.one);
    jacobians.add((x, y, z));
    for (var j = 2; j <= 256; j++) {
      (x, y, z) = _addAffineBig(x, y, z, base);
      jacobians.add((x, y, z));
    }
    final affines = _toAffinesBig(jacobians);
    table.add(affines.sublist(0, 255));
    base = affines[255];
  }
  return table;
}

/// k times G in Jacobian coordinates from the 8-bit window
/// table: one scalar byte per window, adding the precomputed
/// multiple. The scalar arrives reduced modulo [n], non-zero.
(BigInt, BigInt, BigInt) _generatorJacobianBig(BigInt scalar) {
  final bytes = toBytes(scalar);
  var (x, y, z) = (BigInt.zero, BigInt.one, BigInt.zero);
  for (var window = 0; window < 32; window++) {
    final byte = bytes[31 - window];
    if (byte != 0) {
      (x, y, z) = _addAffineBig(x, y, z, _generatorTableBig[window][byte - 1]);
    }
  }
  return (x, y, z);
}

/// k1 times p1 plus k2 times p2, as BIP-340 verification
/// needs (s times G minus e times P). If one point is the
/// generator, its part comes from the precomputed table and
/// the other runs in wNAF-4; otherwise Shamir's trick shares
/// one doubling chain between both scalars.
Point _multiplyAndAddBig(BigInt k1, Point p1, BigInt k2, Point p2) {
  if (p1 == null) return _multiplyBig(k2, p2);
  if (p2 == null) return _multiplyBig(k1, p1);
  final e1 = k1 % n;
  final e2 = k2 % n;
  if (e1 == BigInt.zero) return _multiplyBig(e2, p2);
  if (e2 == BigInt.zero) return _multiplyBig(e1, p1);
  if (p1 == generator || p2 == generator) {
    final (gx, gy, gz) = _generatorJacobianBig(p1 == generator ? e1 : e2);
    final (px, py, pz) = _multiplyJacobianBig(
      p1 == generator ? e2 : e1,
      p1 == generator ? p2 : p1,
    );
    final (x, y, z) = _addJacobiansBig(gx, gy, gz, px, py, pz);
    return _toAffineBig(x, y, z);
  }
  final d1 = _naf(e1);
  final d2 = _naf(e2);
  final oddMultiples1 = _oddMultiplesOfBig(p1);
  final oddMultiples2 = _oddMultiplesOfBig(p2);
  final length = d1.length > d2.length ? d1.length : d2.length;
  var (x, y, z) = (BigInt.zero, BigInt.one, BigInt.zero);
  for (var i = length - 1; i >= 0; i--) {
    (x, y, z) = _doubleBig(x, y, z);
    if (i < d1.length) (x, y, z) = _addDigitBig(x, y, z, oddMultiples1, d1[i]);
    if (i < d2.length) (x, y, z) = _addDigitBig(x, y, z, oddMultiples2, d2[i]);
  }
  return _toAffineBig(x, y, z);
}

final _mask32 = BigInt.from(0xffffffff);

/// [v] as [length] big-endian bytes (32 by default, the size
/// of a key or a scalar); high bytes beyond [length] are
/// dropped. Written in 32-bit blocks: verification converts
/// three scalars per signature, and the byte-at-a-time loop
/// measured ~2.5 us against ~0.4 us blocked, same bytes out
/// (negative values keep their two's-complement low bytes,
/// lengths that are not a multiple of four keep their tail).
Uint8List toBytes(BigInt v, [int length = 32]) {
  final out = Uint8List(length);
  final data = ByteData.sublistView(out);
  var x = v;
  var i = length - 4;
  for (; i >= 0; i -= 4) {
    data.setUint32(i, (x & _mask32).toInt());
    x >>= 32;
  }
  for (i += 3; i >= 0; i--) {
    out[i] = (x & BigInt.from(0xff)).toInt();
    x >>= 8;
  }
  return out;
}

/// Big-endian [bytes] back to the integer they encode, the
/// inverse of [toBytes]. A [Uint8List] (every hot caller:
/// signature halves, challenge hash, public key) is read in
/// 32-bit blocks, ~0.7 us against ~2.5 us byte at a time;
/// any other list keeps the plain loop, so values outside
/// byte range behave exactly as before.
BigInt toInt(List<int> bytes) {
  if (bytes is! Uint8List) {
    var v = BigInt.zero;
    for (final b in bytes) {
      v = (v << 8) | BigInt.from(b);
    }
    return v;
  }
  final data = ByteData.sublistView(bytes);
  var v = BigInt.zero;
  var i = 0;
  final full = bytes.length - bytes.length % 4;
  for (; i < full; i += 4) {
    v = (v << 32) | BigInt.from(data.getUint32(i));
  }
  for (; i < bytes.length; i++) {
    v = (v << 8) | BigInt.from(bytes[i]);
  }
  return v;
}
