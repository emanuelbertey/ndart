/// La multiplicación jacobiana debe dar lo mismo que add en afín.
import 'package:ndart/keys.dart';
import 'package:ndart/curve.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/verify.dart';
import 'package:test/test.dart';

void main() {
  test('1G, 2G conocido, nG infinito, (n-1)G = -G', () {
    expect(multiply(BigInt.one, generator), generator);
    final dosG = multiply(BigInt.two, generator)!;
    expect(bytesToHex(toBytes(dosG.$1)),
        'c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5');
    expect(
        bytesToHex(toBytes(dosG.$2)),
        '1ae168fea63dc339a3c58419466ceaee f7f632653266d0e1236431a950cfe52a'
            .replaceAll(' ', ''));
    expect(multiply(n, generator), isNull);
    expect(multiply(BigInt.zero, generator), isNull);
    final menosG = multiply(n - BigInt.one, generator)!;
    expect(menosG.$1, generator.$1);
    expect(menosG.$2, p - generator.$2);
  });

  test('escalares chicos coinciden con add repetido', () {
    var acumulado = null as Point;
    for (var k = 1; k <= 20; k++) {
      acumulado = add(acumulado, generator);
      expect(multiply(BigInt.from(k), generator), acumulado, reason: 'k=$k');
    }
  });

  test('Shamir k1·G + k2·P coincide con hacerlo por separado', () {
    final punto = multiply(BigInt.from(7), generator);
    for (final (k1, k2) in [(0, 0), (1, 0), (0, 5), (13, 29), (255, 128)]) {
      final junto =
          multiplyAndAdd(BigInt.from(k1), generator, BigInt.from(k2), punto);
      final separado = add(multiply(BigInt.from(k1), generator),
          multiply(BigInt.from(k2), punto));
      expect(junto, separado, reason: 'k1=$k1 k2=$k2');
    }
    // s·G − e·P con escalares grandes, como en verificar.
    final s = BigInt.parse('fedcba9876543210' * 4, radix: 16);
    final e = BigInt.parse('0123456789abcdef' * 4, radix: 16);
    expect(multiplyAndAdd(s, generator, (n - e) % n, punto),
        add(multiply(s, generator), multiply((n - e) % n, punto)));
  });

  test('wNAF: bordes de ventana y escalares partidos', () {
    // (n-2)G = -2G y (n-7)G = -7G: dígitos negativos al tope.
    final dosG = multiply(BigInt.two, generator)!;
    expect(multiply(n - BigInt.two, generator), (dosG.$1, p - dosG.$2));
    final sieteG = multiply(BigInt.from(7), generator)!;
    expect(multiply(n - BigInt.from(7), generator), (sieteG.$1, p - sieteG.$2));
    // k·G = k1·G + k2·G con k = k1 + k2, escalares grandes fijos.
    final k1 = BigInt.parse('0123456789abcdef' * 4, radix: 16);
    final k2 = BigInt.parse('fedcba9876543210' * 4, radix: 16);
    expect(multiply(k1 + k2, generator),
        add(multiply(k1, generator), multiply(k2, generator)));
    // Shamir con un escalar cero y con los dos cero.
    expect(multiplyAndAdd(BigInt.zero, generator, k2, sieteG),
        multiply(k2, sieteG));
    expect(multiplyAndAdd(BigInt.zero, generator, BigInt.zero, sieteG), isNull);
  });

  test('GLV: k·P coincide con la tabla del generador', () {
    // P = d·G, así k·P tiene que ser (k·d mod n)·G, que sale
    // por la tabla precomputada: un camino independiente del
    // split GLV de _multiplyJacobian. Escalares grandes fijos
    // (deterministas) y bordes donde una mitad puede dar cero
    // o negativa.
    final d = BigInt.parse('1234567890abcdef' * 4, radix: 16);
    final punto = multiply(d, generator);
    final escalares = [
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
    for (final k in escalares) {
      expect(multiply(k, punto), multiply((k * d) % n, generator),
          reason: 'k=${k.toRadixString(16)}');
    }
    // Otro punto y multiplyAndAdd s·G + e·P, como verificar.
    final d2 = BigInt.parse('0f0e0d0c0b0a0908' * 4, radix: 16);
    final punto2 = multiply(d2, generator);
    final s = BigInt.parse('13579bdf02468ace' * 4, radix: 16);
    final e = BigInt.parse('2468ace013579bdf' * 4, radix: 16);
    expect(multiplyAndAdd(s, generator, e, punto2),
        multiply((s + e * d2) % n, generator));
    expect(multiply(e, punto2), multiply((e * d2) % n, generator));
  });

  test('toBytes/toInt por bloques: largos y negativos', () {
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
        expect(toBytes(v, length), refBytes(v, length),
            reason: 'v=$v length=$length');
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

  test('firmar y verificar sigue andando; firma tocada no', () {
    final claves = NostrKeys.fromPrivateKey('0' * 63 + '1');
    final mensaje = hexToBytes('ab' * 32);
    final firma = claves.sign(mensaje);
    expect(verifySignature(claves.publicKey, mensaje, firma), isTrue);
    final tocada = '${firma.substring(0, 127)}'
        '${firma[127] == '0' ? '1' : '0'}';
    expect(verifySignature(claves.publicKey, mensaje, tocada), isFalse);
  });
}
