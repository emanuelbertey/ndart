/// Cola de salida: el tope es en bytes UTF-8, no en caracteres
/// (banco/bench_cola_utf8.py mide lo mismo con un consumidor
/// lento Python: contando caracteres acumulaba ~3x el tope), y
/// los bytes compartidos de la difusión se cuentan por su
/// largo sin re-codificar.
import 'dart:convert';
import 'dart:typed_data';

import 'package:ndart/output_queue.dart';
import 'package:test/test.dart';

void main() {
  test('la cola satura por bytes UTF-8, no por caracteres', () {
    var saturada = false;
    final cola = OutputQueue(1000, onSaturate: () => saturada = true);
    // 400 caracteres CJK = 1.200 bytes: contando caracteres
    // (400 < 1.000) no saturaba nunca.
    cola.enqueue('漢' * 400);
    expect(saturada, isTrue);
    expect(cola.closed, isTrue);
    expect(cola.queuedBytes, 0); // lo encolado se descarta
  });

  test('bytes compartidos se cuentan por largo y saturan igual', () {
    var saturada = false;
    final cola = OutputQueue(1000, onSaturate: () => saturada = true);
    final bytes = utf8.encode('漢' * 200); // 600 bytes
    cola.enqueueBytes(bytes);
    expect(saturada, isFalse);
    expect(cola.queuedBytes, 600);
    cola.enqueueBytes(bytes);
    expect(saturada, isTrue);
  });

  test('tras cerrar, encolar texto y bytes es no-op', () {
    final cola = OutputQueue(1000, onSaturate: () {});
    cola.close();
    cola.enqueue('漢' * 400);
    cola.enqueueBytes(Uint8List(2000));
    expect(cola.queuedBytes, 0);
  });
}
