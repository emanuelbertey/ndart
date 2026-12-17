/// La multiplicación jacobiana debe dar lo mismo que sumar en afín.
import 'package:ndart/keys.dart';
import 'package:ndart/curva.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/verificar.dart';
import 'package:test/test.dart';

void main() {
  test('1G, 2G conocido, nG infinito, (n-1)G = -G', () {
    expect(multiplicar(BigInt.one, generador), generador);
    final dosG = multiplicar(BigInt.two, generador)!;
    expect(bytesAHex(aBytes(dosG.$1)),
        'c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5');
    expect(
        bytesAHex(aBytes(dosG.$2)),
        '1ae168fea63dc339a3c58419466ceaee f7f632653266d0e1236431a950cfe52a'
            .replaceAll(' ', ''));
    expect(multiplicar(n, generador), isNull);
    expect(multiplicar(BigInt.zero, generador), isNull);
    final menosG = multiplicar(n - BigInt.one, generador)!;
    expect(menosG.$1, generador.$1);
    expect(menosG.$2, p - generador.$2);
  });

  test('escalares chicos coinciden con sumar repetido', () {
    var acumulado = null as Punto;
    for (var k = 1; k <= 20; k++) {
      acumulado = sumar(acumulado, generador);
      expect(multiplicar(BigInt.from(k), generador), acumulado, reason: 'k=$k');
    }
  });

  test('Shamir k1·G + k2·P coincide con hacerlo por separado', () {
    final punto = multiplicar(BigInt.from(7), generador);
    for (final (k1, k2) in [(0, 0), (1, 0), (0, 5), (13, 29), (255, 128)]) {
      final junto =
          multiplicarYSumar(BigInt.from(k1), generador, BigInt.from(k2), punto);
      final separado = sumar(multiplicar(BigInt.from(k1), generador),
          multiplicar(BigInt.from(k2), punto));
      expect(junto, separado, reason: 'k1=$k1 k2=$k2');
    }
    // s·G − e·P con escalares grandes, como en verificar.
    final s = BigInt.parse('fedcba9876543210' * 4, radix: 16);
    final e = BigInt.parse('0123456789abcdef' * 4, radix: 16);
    expect(multiplicarYSumar(s, generador, (n - e) % n, punto),
        sumar(multiplicar(s, generador), multiplicar((n - e) % n, punto)));
  });

  test('wNAF: bordes de ventana y escalares partidos', () {
    // (n-2)G = -2G y (n-7)G = -7G: dígitos negativos al tope.
    final dosG = multiplicar(BigInt.two, generador)!;
    expect(multiplicar(n - BigInt.two, generador), (dosG.$1, p - dosG.$2));
    final sieteG = multiplicar(BigInt.from(7), generador)!;
    expect(
        multiplicar(n - BigInt.from(7), generador), (sieteG.$1, p - sieteG.$2));
    // k·G = k1·G + k2·G con k = k1 + k2, escalares grandes fijos.
    final k1 = BigInt.parse('0123456789abcdef' * 4, radix: 16);
    final k2 = BigInt.parse('fedcba9876543210' * 4, radix: 16);
    expect(multiplicar(k1 + k2, generador),
        sumar(multiplicar(k1, generador), multiplicar(k2, generador)));
    // Shamir con un escalar cero y con los dos cero.
    expect(multiplicarYSumar(BigInt.zero, generador, k2, sieteG),
        multiplicar(k2, sieteG));
    expect(
        multiplicarYSumar(BigInt.zero, generador, BigInt.zero, sieteG), isNull);
  });

  test('firmar y verificar sigue andando; firma tocada no', () {
    final claves = NostrKeys.fromPrivateKey('0' * 63 + '1');
    final mensaje = hexABytes('ab' * 32);
    final firma = claves.sign(mensaje);
    expect(verificarFirma(claves.publicKey, mensaje, firma), isTrue);
    final tocada = '${firma.substring(0, 127)}'
        '${firma[127] == '0' ? '1' : '0'}';
    expect(verificarFirma(claves.publicKey, mensaje, tocada), isFalse);
  });
}
