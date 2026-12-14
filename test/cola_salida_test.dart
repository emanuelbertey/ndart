/// Cola de salida: el tope es en bytes UTF-8, no en caracteres
/// (banco/bench_cola_utf8.py mide lo mismo con un consumidor
/// lento Python: contando caracteres acumulaba ~3x el tope).
import 'dart:convert';

import 'package:ndart/cola_salida.dart';
import 'package:test/test.dart';

void main() {
  test('largoUtf8 coincide con utf8.encode', () {
    for (final s in [
      '',
      'ascii',
      'áéíóú ñ', // 2 bytes por carácter acentuado
      '漢字漢字', // 3 bytes por carácter CJK
      '🎉🎉', // par surrogate: 4 bytes
      'mezcla á 漢 🎉 z',
      '\uD800', // surrogate suelto: U+FFFD, 3 bytes
      '\uDC00',
      'a\uD800b',
      'x' * 90000,
      '漢' * 30000,
    ]) {
      expect(largoUtf8(s), utf8.encode(s).length, reason: 'largo de "$s"');
    }
  });

  test('la cola satura por bytes UTF-8, no por caracteres', () {
    var saturada = false;
    final cola = ColaSalida(1000, alSaturar: () => saturada = true);
    // 400 caracteres CJK = 1.200 bytes: contando caracteres
    // (400 < 1.000) no saturaba nunca.
    cola.encolar('漢' * 400);
    expect(saturada, isTrue);
    expect(cola.cerrada, isTrue);
    expect(cola.bytesEncolados, 0); // lo encolado se descarta
  });

  test('bytes precontados de la difusión mandan sobre el texto', () {
    var saturada = false;
    final cola = ColaSalida(1000, alSaturar: () => saturada = true);
    cola.encolar('漢' * 200, 600);
    expect(saturada, isFalse);
    expect(cola.bytesEncolados, 600);
    cola.encolar('漢' * 200, 600);
    expect(saturada, isTrue);
  });
}
