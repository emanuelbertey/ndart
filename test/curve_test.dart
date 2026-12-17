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
    expect(bytesAHex(toBytes(dosG.$1)),
        'c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5');
    expect(
        bytesAHex(toBytes(dosG.$2)),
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
    expect(
        multiply(n - BigInt.from(7), generator), (sieteG.$1, p - sieteG.$2));
    // k·G = k1·G + k2·G con k = k1 + k2, escalares grandes fijos.
    final k1 = BigInt.parse('0123456789abcdef' * 4, radix: 16);
    final k2 = BigInt.parse('fedcba9876543210' * 4, radix: 16);
    expect(multiply(k1 + k2, generator),
        add(multiply(k1, generator), multiply(k2, generator)));
    // Shamir con un escalar cero y con los dos cero.
    expect(multiplyAndAdd(BigInt.zero, generator, k2, sieteG),
        multiply(k2, sieteG));
    expect(
        multiplyAndAdd(BigInt.zero, generator, BigInt.zero, sieteG), isNull);
  });

  test('firmar y verificar sigue andando; firma tocada no', () {
    final claves = NostrKeys.fromPrivateKey('0' * 63 + '1');
    final mensaje = hexABytes('ab' * 32);
    final firma = claves.sign(mensaje);
    expect(verifySignature(claves.publicKey, mensaje, firma), isTrue);
    final tocada = '${firma.substring(0, 127)}'
        '${firma[127] == '0' ? '1' : '0'}';
    expect(verifySignature(claves.publicKey, mensaje, tocada), isFalse);
  });
}
