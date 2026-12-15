/// Curva secp256k1: constantes y aritmética de puntos (BigInt).
///
/// The secp256k1 curve: constants and point arithmetic over
/// [BigInt]. This is the arithmetic BIP-340 signing and
/// verification (NIP-01) stand on; it is fast enough to verify
/// every event the relay receives, with Jacobian coordinates,
/// wNAF-4 scalar multiplication, a precomputed table for the
/// generator and a pseudo-Mersenne reduction instead of `% p`.
library;

import 'dart:typed_data';

/// The field prime: coordinates live modulo [p], where
/// p = 2^256 - 2^32 - 977.
final p = BigInt.parse(
    'FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F',
    radix: 16);
/// The group order: scalars live modulo [n], so multiplying
/// any point by [n] gives the point at infinity.
final n = BigInt.parse(
    'FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141',
    radix: 16);
/// The generator point G: a public key is the private scalar
/// times [generador].
final generador = (
  BigInt.parse(
      '79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798',
      radix: 16),
  BigInt.parse(
      '483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8',
      radix: 16),
);

/// An affine curve point (x, y), or null for the point at
/// infinity (the group identity).
typedef Punto = (BigInt, BigInt)?;

/// Reducción módulo p por pliegue pseudo-Mersenne: p = 2^256 −
/// 2^32 − 977, así 2^256 ≡ 2^32 + 977 (mod p) y un producto se
/// reduce partiendo en mitades de 256 bits y sumando la alta por
/// esa constante, dos veces, en vez de la división que hace
/// `x % p` de BigInt. Es el costo dominante de verificar una
/// firma: ~2.300 reducciones por verificación (256 duplicaciones
/// + sumas wNAF, cada una con 7-10 `% p`). Medido A/B en la misma
/// corrida: mul+reducción 385-390 → 283-297 ns/op y
/// verificarFirma 1,81-2,01 → 1,52-1,95 ms/op en 4 rondas
/// alternadas, mediana 1,87 → 1,72 ms (~8 % menos CPU por
/// firma, banco/bench_verificar.dart 300).
///
/// Dominio: |x| < 16·p², que cubre todos los usos de acá
/// (productos de dos valores en [0, p), e² con e < 3p, r² con
/// |r| < 2p, y los y3 que pueden salir negativos). Con ese tope
/// el segundo pliegue deja r < 2^256 + 2^68 < 2p y alcanza una
/// resta condicional. Fuera de ese dominio usar `% p`.
///
/// Reduction modulo [p] by pseudo-Mersenne folding: since
/// 2^256 is congruent to 2^32 + 977 (mod p), a product is
/// reduced by splitting it into 256-bit halves and folding
/// the high half back twice, instead of the division `% p`
/// does. This is the dominant cost of verifying a signature
/// (about 2,300 reductions per verification), so the fold is
/// measured to save roughly 8 percent of the CPU per
/// signature. Its domain is |x| below 16 p squared, which
/// covers every use here; outside it, use `% p`.
final _mascara256 = (BigInt.one << 256) - BigInt.one;
final _constanteReduccion = (BigInt.one << 32) + BigInt.from(977);

BigInt _reducir(BigInt x) {
  if (x < BigInt.zero) {
    final r = _reducir(-x);
    return r == BigInt.zero ? r : p - r;
  }
  var r = (x & _mascara256) + (x >> 256) * _constanteReduccion;
  r = (r & _mascara256) + (r >> 256) * _constanteReduccion;
  if (r >= p) r -= p;
  return r;
}

/// Adds two affine points; null is the identity, and a point
/// plus its opposite is null. This plain affine form (one
/// modular inverse per addition) is for occasional additions;
/// scalar multiplication uses Jacobian coordinates instead.
Punto sumar(Punto a, Punto b) {
  if (a == null) return b;
  if (b == null) return a;
  final (x1, y1) = a;
  final (x2, y2) = b;
  if (x1 == x2 && (y1 + y2) % p == BigInt.zero) return null;
  final BigInt lambda;
  if (x1 == x2 && y1 == y2) {
    lambda = _reducir(
        _reducir(BigInt.from(3) * x1 * x1) * (BigInt.two * y1).modInverse(p));
  } else {
    lambda = _reducir((y2 - y1) * (x2 - x1).modInverse(p));
  }
  final x3 = _reducir(lambda * lambda - x1 - x2);
  return (x3, _reducir(lambda * (x1 - x3) - y1));
}

/// Multiplicación escalar en coordenadas jacobianas (X, Y, Z), con
/// x = X/Z², y = Y/Z³: duplicar y sumar no invierten módulo p, solo
/// se invierte una vez al volver a afín. En afín cada suma hacía un
/// modInverse (~256 por multiplicación) y verificar una firma
/// costaba ~40 ms; así baja a unos pocos ms. Misma API afín.
///
/// El escalar va en wNAF de ventana 4 (dígitos ±1, ±3, ±5, ±7):
/// ~1 suma cada 5 bits en vez de 1 cada 2 del binario. La tabla de
/// impares del punto base queda afín para usar la suma mixta.
///
/// Scalar multiplication `k` times [punto], in Jacobian
/// coordinates (x = X/Z^2, y = Y/Z^3) so doubling and adding
/// need no modular inverse; only the final conversion back
/// to affine inverts once. The scalar runs in wNAF with
/// window 4 (digits plus/minus 1, 3, 5, 7), about one
/// addition every 5 bits instead of one every 2. When
/// [punto] is [generador], a precomputed table answers with
/// 32 mixed additions and no doublings at all. The scalar is
/// reduced modulo [n]; a null point or a zero scalar gives
/// null.
Punto multiplicar(BigInt k, Punto punto) {
  if (punto == null) return null;
  final escalar = k % n;
  if (escalar == BigInt.zero) return null;
  final (x, y, z) = punto == generador
      ? _generadorJacobiano(escalar)
      : _multiplicarJacobiano(escalar, punto);
  return _aAfin(x, y, z);
}

/// k·punto en jacobiano, wNAF-4. [escalar] ya reducido y no nulo.
///
/// `escalar` times the point in Jacobian coordinates, wNAF-4;
/// the scalar arrives already reduced and non-zero.
(BigInt, BigInt, BigInt) _multiplicarJacobiano(
    BigInt escalar, (BigInt, BigInt) punto) {
  final digitos = _naf(escalar);
  final impares = _imparesDe(punto);
  var (x, y, z) = (BigInt.zero, BigInt.one, BigInt.zero);
  for (var i = digitos.length - 1; i >= 0; i--) {
    (x, y, z) = _duplicar(x, y, z);
    (x, y, z) = _sumarDigito(x, y, z, impares, digitos[i]);
  }
  return (x, y, z);
}

/// Tabla precomputada de múltiplos del generador, ventana de 8 bits:
/// `_tablaGenerador[i][j - 1] = j · 256^i · G` en afín, para
/// i en 0..31 y j en 1..255. Con ella k·G son 32 sumas mixtas y
/// ninguna duplicación (la cadena de 256 duplicaciones es lo caro
/// de multiplicar). Se arma una vez por isolate, al primer uso:
/// cada ventana suma su base 255 veces en jacobiano y pasa a afín
/// con una sola inversión por lote; el múltiplo 256 de una ventana
/// es la base de la siguiente.
///
/// Precomputed multiples of the generator, 8-bit windows:
/// entry i, j - 1 is j times 256^i times G, in affine form,
/// for i in 0..31 and j in 1..255. With it, k times G is 32
/// mixed additions and no doublings. Built once per isolate
/// on first use, one batch inversion per window.
final _tablaGenerador = _armarTablaGenerador();

List<List<(BigInt, BigInt)>> _armarTablaGenerador() {
  final tabla = <List<(BigInt, BigInt)>>[];
  var base = generador;
  for (var ventana = 0; ventana < 32; ventana++) {
    final jacobianos = <(BigInt, BigInt, BigInt)>[];
    var (x, y, z) = (base.$1, base.$2, BigInt.one);
    jacobianos.add((x, y, z));
    for (var j = 2; j <= 256; j++) {
      (x, y, z) = _sumarAfin(x, y, z, base);
      jacobianos.add((x, y, z));
    }
    final afines = _aAfines(jacobianos);
    tabla.add(afines.sublist(0, 255));
    base = afines[255];
  }
  return tabla;
}

/// k·G en jacobiano con la tabla de ventana 8: un byte del escalar
/// por ventana, suma mixta del múltiplo ya precomputado.
/// [escalar] ya reducido módulo n y no nulo.
///
/// k times G in Jacobian coordinates from the 8-bit window
/// table: one scalar byte per window, adding the precomputed
/// multiple. The scalar arrives reduced modulo [n], non-zero.
(BigInt, BigInt, BigInt) _generadorJacobiano(BigInt escalar) {
  final bytes = aBytes(escalar);
  var (x, y, z) = (BigInt.zero, BigInt.one, BigInt.zero);
  for (var ventana = 0; ventana < 32; ventana++) {
    final byte = bytes[31 - ventana];
    if (byte != 0) {
      (x, y, z) = _sumarAfin(x, y, z, _tablaGenerador[ventana][byte - 1]);
    }
  }
  return (x, y, z);
}

/// k1·p1 + k2·p2, como pide verificar BIP-340 (s·G − e·P). Si un
/// punto es el generador, su parte sale de la tabla precomputada
/// (32 sumas, sin duplicaciones) y la otra va en wNAF-4; si no,
/// Shamir: una sola cadena de duplicaciones para los dos
/// escalares, cada uno en wNAF-4.
///
/// k1 times p1 plus k2 times p2, as BIP-340 verification
/// needs (s times G minus e times P). If one point is the
/// generator, its part comes from the precomputed table and
/// the other runs in wNAF-4; otherwise Shamir's trick shares
/// one doubling chain between both scalars.
Punto multiplicarYSumar(BigInt k1, Punto p1, BigInt k2, Punto p2) {
  if (p1 == null) return multiplicar(k2, p2);
  if (p2 == null) return multiplicar(k1, p1);
  final e1 = k1 % n;
  final e2 = k2 % n;
  if (e1 == BigInt.zero) return multiplicar(e2, p2);
  if (e2 == BigInt.zero) return multiplicar(e1, p1);
  if (p1 == generador || p2 == generador) {
    final (gx, gy, gz) = _generadorJacobiano(p1 == generador ? e1 : e2);
    final (px, py, pz) = _multiplicarJacobiano(
        p1 == generador ? e2 : e1, p1 == generador ? p2 : p1);
    final (x, y, z) = _sumarJacobianos(gx, gy, gz, px, py, pz);
    return _aAfin(x, y, z);
  }
  final d1 = _naf(e1);
  final d2 = _naf(e2);
  final impares1 = _imparesDe(p1);
  final impares2 = _imparesDe(p2);
  final largo = d1.length > d2.length ? d1.length : d2.length;
  var (x, y, z) = (BigInt.zero, BigInt.one, BigInt.zero);
  for (var i = largo - 1; i >= 0; i--) {
    (x, y, z) = _duplicar(x, y, z);
    if (i < d1.length) (x, y, z) = _sumarDigito(x, y, z, impares1, d1[i]);
    if (i < d2.length) (x, y, z) = _sumarDigito(x, y, z, impares2, d2[i]);
  }
  return _aAfin(x, y, z);
}

/// Dígitos wNAF-4 de [k] > 0, del menos al más significativo:
/// impares en ±1..±7 y al menos 3 ceros tras cada dígito no nulo.
/// Con limbs de 32 bits en int: desplazar un BigInt por bit
/// asignaba 256 BigInt por multiplicación.
///
/// The wNAF-4 digits of k (positive), least significant
/// first: odd digits in plus/minus 1..7 with at least three
/// zeros after each non-zero digit. Computed on 32-bit int
/// limbs, because shifting a [BigInt] bit by bit allocated
/// 256 of them per multiplication.
List<int> _naf(BigInt k) {
  final bytes = aBytes(k);
  // 9 limbs: el dígito wNAF puede caer en el bit 256.
  final limbs = List<int>.filled(9, 0);
  for (var i = 0; i < 8; i++) {
    final b = 28 - 4 * i;
    limbs[i] = (bytes[b] << 24) |
        (bytes[b + 1] << 16) |
        (bytes[b + 2] << 8) |
        bytes[b + 3];
  }
  final digitos = <int>[];
  var tope = 8;
  while (tope > 0 && limbs[tope] == 0) {
    tope--;
  }
  while (tope > 0 || limbs[0] != 0) {
    if (limbs[0].isOdd) {
      var d = limbs[0] & 15;
      if (d >= 8) d -= 16;
      digitos.add(d);
      limbs[0] -= d;
    } else {
      digitos.add(0);
    }
    for (var i = 0; i < tope; i++) {
      limbs[i] = (limbs[i] >> 1) | ((limbs[i + 1] & 1) << 31);
    }
    limbs[tope] >>= 1;
    while (tope > 0 && limbs[tope] == 0) {
      tope--;
    }
  }
  return digitos;
}

/// Tabla [1, 3, 5, 7]·punto en afín. La de G se cachea (es la mitad
/// de cada verificación); la de un pubkey se arma por llamada con
/// una sola inversión por lote para los tres múltiplos. Cachearla
/// por punto se probó y NO rindió (A/B intercalado con
/// banco/bench_verificar.dart, 300 rep.: 2,35-2,51 ms/firma sin
/// caché vs 2,45-2,61 con caché; el hash del record de BigInt se
/// come lo que ahorra no rearmar la tabla).
///
/// The table 1, 3, 5, 7 times the point, in affine form.
/// The generator's is cached; a public key's is built per
/// call with one batch inversion, because caching it per
/// point measured slower than rebuilding it.
List<(BigInt, BigInt)> _imparesDe((BigInt, BigInt) punto) =>
    punto == generador ? _imparesGenerador : _impares(punto);

final _imparesGenerador = _impares(generador);

List<(BigInt, BigInt)> _impares((BigInt, BigInt) punto) {
  final dos = _duplicar(punto.$1, punto.$2, BigInt.one);
  final dosAfin = _aAfin(dos.$1, dos.$2, dos.$3)!;
  final tres = _sumarAfin(dos.$1, dos.$2, dos.$3, punto);
  final cinco = _sumarAfin(tres.$1, tres.$2, tres.$3, dosAfin);
  final siete = _sumarAfin(cinco.$1, cinco.$2, cinco.$3, dosAfin);
  return [
    punto,
    ..._aAfines([tres, cinco, siete])
  ];
}

/// Varios jacobianos a afín con un solo modInverse (inversión por
/// lote: prefijos de productos de Z y vuelta atrás).
///
/// Several Jacobian points to affine with a single modular
/// inverse (batch inversion: prefix products of the Z
/// coordinates, then a backward pass).
List<(BigInt, BigInt)> _aAfines(List<(BigInt, BigInt, BigInt)> puntos) {
  final prefijos = <BigInt>[];
  var producto = BigInt.one;
  for (final punto in puntos) {
    producto = _reducir(producto * punto.$3);
    prefijos.add(producto);
  }
  var inverso = producto.modInverse(p);
  final salida =
      List<(BigInt, BigInt)>.filled(puntos.length, (BigInt.zero, BigInt.zero));
  for (var i = puntos.length - 1; i >= 0; i--) {
    final zInv = i == 0 ? inverso : _reducir(inverso * prefijos[i - 1]);
    inverso = _reducir(inverso * puntos[i].$3);
    final zInv2 = _reducir(zInv * zInv);
    salida[i] = (
      _reducir(puntos[i].$1 * zInv2),
      _reducir(_reducir(puntos[i].$2 * zInv2) * zInv)
    );
  }
  return salida;
}

/// Suma el múltiplo que indica el dígito wNAF (negativo = opuesto,
/// que en afín es negar la y).
///
/// Adds the multiple a wNAF digit names; a negative digit
/// adds the opposite point, which in affine form is negating
/// its y.
(BigInt, BigInt, BigInt) _sumarDigito(
    BigInt x, BigInt y, BigInt z, List<(BigInt, BigInt)> impares, int digito) {
  if (digito == 0) return (x, y, z);
  final punto = impares[(digito.abs() - 1) ~/ 2];
  return _sumarAfin(x, y, z, digito > 0 ? punto : (punto.$1, p - punto.$2));
}

/// One Jacobian point back to affine; a zero Z is the point
/// at infinity, returned as null.
Punto _aAfin(BigInt x, BigInt y, BigInt z) {
  if (z == BigInt.zero) return null;
  final zInv = z.modInverse(p);
  final zInv2 = _reducir(zInv * zInv);
  return (_reducir(x * zInv2), _reducir(_reducir(y * zInv2) * zInv));
}

final _tres = BigInt.from(3);
final _cuatro = BigInt.from(4);
final _ocho = BigInt.from(8);

/// Duplicación jacobiana para a = 0 (secp256k1). Pocas reducciones
/// módulo p: cada `% p` de BigInt es una división y dominan el
/// costo (256 duplicaciones por multiplicación). D = 4·x·y² sale
/// directo en vez de 2·((x+y²)² − x² − y⁴), E = 3·x² queda sin
/// reducir (< 3p, su cuadrado se reduce una vez) y x3 se ajusta
/// sumando p en vez de dividir. Entradas con x, y, z en [0, p).
///
/// Jacobian doubling for a = 0 (secp256k1), with as few
/// reductions modulo [p] as possible: each `% p` is a
/// division and they dominate the cost (256 doublings per
/// multiplication). Inputs have x, y and z in [0, p).
(BigInt, BigInt, BigInt) _duplicar(BigInt x, BigInt y, BigInt z) {
  if (z == BigInt.zero || y == BigInt.zero) {
    return (BigInt.zero, BigInt.one, BigInt.zero);
  }
  final a = _reducir(x * x);
  final b = _reducir(y * y);
  final c = _reducir(b * b);
  var d = _reducir(x * b) * _cuatro;
  if (d >= p) d -= p;
  if (d >= p) d -= p;
  if (d >= p) d -= p;
  final e = _tres * a;
  final f = _reducir(e * e);
  var x3 = f - BigInt.two * d;
  if (x3 < BigInt.zero) x3 += BigInt.two * p;
  if (x3 >= p) x3 -= p;
  final y3 = _reducir(e * (d - x3) - _ocho * c);
  var z3 = _reducir(y * z) * BigInt.two;
  if (z3 >= p) z3 -= p;
  return (x3, y3, z3);
}

/// Suma jacobiano (x, y, z) + afín [otro] (suma mixta, sin
/// inversión), con las mismas reducciones ahorradas que
/// [_duplicar]: h y x3 se ajustan con sumas de p, I = 4·h² y
/// r = 2·(s2 − y) quedan sin reducir, z3 = 2·z·h directo.
///
/// Mixed addition: a Jacobian point plus an affine one, with
/// no inversion and the same saved reductions as doubling.
(BigInt, BigInt, BigInt) _sumarAfin(
    BigInt x, BigInt y, BigInt z, (BigInt, BigInt) otro) {
  if (z == BigInt.zero) return (otro.$1, otro.$2, BigInt.one);
  final z2 = _reducir(z * z);
  final u2 = _reducir(otro.$1 * z2);
  final s2 = _reducir(_reducir(otro.$2 * z) * z2);
  var h = u2 - x;
  if (h < BigInt.zero) h += p;
  if (h == BigInt.zero) {
    // Mismo x: o es el mismo punto (duplicar) o su opuesto (infinito).
    if (s2 != y) return (BigInt.zero, BigInt.one, BigInt.zero);
    return _duplicar(x, y, z);
  }
  final hh = _reducir(h * h);
  final i = _cuatro * hh;
  final j = _reducir(h * i);
  final r = BigInt.two * (s2 - y);
  final v = _reducir(x * i);
  var x3 = _reducir(r * r) - j - BigInt.two * v;
  if (x3 < BigInt.zero) x3 += _tres * p;
  if (x3 >= p) x3 -= p;
  if (x3 >= p) x3 -= p;
  final y3 = _reducir(r * (v - x3) - BigInt.two * _reducir(y * j));
  var z3 = _reducir(z * h) * BigInt.two;
  if (z3 >= p) z3 -= p;
  return (x3, y3, z3);
}

/// Suma de dos jacobianos (para juntar la parte de la tabla del
/// generador con la del otro punto en [multiplicarYSumar]).
///
/// Addition of two Jacobian points, to join the generator
/// table's part with the other point's in
/// [multiplicarYSumar].
(BigInt, BigInt, BigInt) _sumarJacobianos(
    BigInt x1, BigInt y1, BigInt z1, BigInt x2, BigInt y2, BigInt z2) {
  if (z1 == BigInt.zero) return (x2, y2, z2);
  if (z2 == BigInt.zero) return (x1, y1, z1);
  final z1z1 = _reducir(z1 * z1);
  final z2z2 = _reducir(z2 * z2);
  final u1 = _reducir(x1 * z2z2);
  final u2 = _reducir(x2 * z1z1);
  final s1 = _reducir(_reducir(y1 * z2) * z2z2);
  final s2 = _reducir(_reducir(y2 * z1) * z1z1);
  var h = u2 - u1;
  if (h < BigInt.zero) h += p;
  if (h == BigInt.zero) {
    if (s1 != s2) return (BigInt.zero, BigInt.one, BigInt.zero);
    return _duplicar(x1, y1, z1);
  }
  final i = _cuatro * _reducir(h * h);
  final j = _reducir(h * i);
  final r = BigInt.two * (s2 - s1);
  final v = _reducir(u1 * i);
  var x3 = _reducir(r * r) - j - BigInt.two * v;
  if (x3 < BigInt.zero) x3 += _tres * p;
  if (x3 >= p) x3 -= p;
  if (x3 >= p) x3 -= p;
  final y3 = _reducir(r * (v - x3) - BigInt.two * _reducir(s1 * j));
  var z3 = _reducir(_reducir(z1 * z2) * h) * BigInt.two;
  if (z3 >= p) z3 -= p;
  return (x3, y3, z3);
}

/// Levanta una x a un punto con y par (BIP-340). null si no está en la curva.
///
/// Lifts an x coordinate to the point with even y, as
/// BIP-340 x-only public keys require; null when x is not
/// on the curve (or not below [p]).
Punto levantarX(BigInt x) {
  if (x >= p) return null;
  final y2 = (x.modPow(BigInt.from(3), p) + BigInt.from(7)) % p;
  var y = y2.modPow((p + BigInt.one) ~/ BigInt.from(4), p);
  if (_reducir(y * y) != y2) return null;
  if (y.isOdd) y = p - y;
  return (x, y);
}

/// [v] as [largo] big-endian bytes (32 by default, the size
/// of a key or a scalar); high bytes beyond [largo] are
/// dropped.
Uint8List aBytes(BigInt v, [int largo = 32]) {
  final out = Uint8List(largo);
  var x = v;
  for (var i = largo - 1; i >= 0; i--) {
    out[i] = (x & BigInt.from(0xff)).toInt();
    x >>= 8;
  }
  return out;
}

/// Big-endian [bytes] back to the integer they encode, the
/// inverse of [aBytes].
BigInt aEntero(List<int> bytes) {
  var v = BigInt.zero;
  for (final b in bytes) {
    v = (v << 8) | BigInt.from(b);
  }
  return v;
}
