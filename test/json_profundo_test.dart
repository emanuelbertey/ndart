// JSON anidado profundo: en 128 KiB entran ~60.000 niveles y
// jsonDecode los materializa en el hilo principal (~30 ms por
// mensaje, banco/bench_json_profundo.py). Se rechaza antes de
// parsear, sin contar corchetes dentro de strings: el content
// de una nota con [[[[...]]]] es texto legítimo.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/almacen_sqlite.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/limites.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('jsonDemasiadoProfundo: tope exacto y strings no cuentan', () {
    String anidado(int n) => '[' * n + ']' * n;
    expect(jsonDemasiadoProfundo(anidado(maxProfundidadJson)), isFalse);
    expect(jsonDemasiadoProfundo(anidado(maxProfundidadJson + 1)), isTrue);
    expect(jsonDemasiadoProfundo('[' * 60000 + ']' * 60000), isTrue);
    // Corchetes en string, con comillas y barras escapadas.
    expect(
        jsonDemasiadoProfundo(jsonEncode([
          'EVENT',
          {'content': '[' * 5000}
        ])),
        isFalse);
    expect(jsonDemasiadoProfundo(r'["\"[[[[", {"a": "}]"}]'), isFalse);
    // Cierres de más no bajan de cero ni esconden profundidad.
    expect(jsonDemasiadoProfundo(']]]]' + anidado(maxProfundidadJson + 1)),
        isTrue);
    // Mensajes Nostr reales: EVENT con tags y REQ con filtros.
    expect(
        jsonDemasiadoProfundo(jsonEncode([
          'REQ',
          'x',
          {
            'kinds': [1],
            '#e': ['a' * 64]
          }
        ])),
        isFalse);
  });

  test('mensaje profundo rechazado por WS y relay sano', () async {
    final dir = await Directory.systemTemp.createTemp('relay_profundo');
    final almacen = AlmacenSqlite.abrir('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.puerto}');
    final cliente = ClienteWs(ws);

    ws.add('[' * 60000 + ']' * 60000);
    final aviso = await cliente.siguiente();
    expect(aviso[0], 'NOTICE');
    expect(aviso[1], contains('anidado'));

    // Nota honesta con corchetes en el content: entra igual.
    final claves = ClavesNostr.generar();
    final nota = Evento.crear(claves, kind: 1, content: '[' * 5000);
    cliente.enviar(['EVENT', nota.aJson()]);
    final ok = await cliente.siguiente();
    expect(ok[0], 'OK');
    expect(ok[2], isTrue, reason: '$ok');

    cliente.enviar([
      'REQ',
      'x',
      {
        'kinds': [1]
      }
    ]);
    expect((await cliente.siguiente())[0], 'EVENT');
    expect((await cliente.siguiente())[0], 'EOSE');

    await ws.close();
    await relay.detener();
    almacen.cerrar();
    await dir.delete(recursive: true);
  });
}
