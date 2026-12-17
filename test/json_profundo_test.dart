// JSON anidado profundo: en 128 KiB entran ~60.000 niveles y
// jsonDecode los materializa en el hilo principal (~30 ms por
// mensaje, banco/bench_json_profundo.py). Se rechaza antes de
// parsear, sin contar corchetes dentro de strings: el content
// de una nota con [[[[...]]]] es texto legítimo. El JSON
// embebido en el content de un kind que lo parsea (kind 0,
// repost) viaja como string y el escaneo externo no lo ve:
// ~19 ms de decode por evento firmado antes de rechazarlo
// (banco/bench_contenido_profundo.py), así que los validadores
// decodifican con boundedJsonDecode.
import 'dart:convert';
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/limits.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('jsonTooDeep: tope exacto y strings no cuentan', () {
    String anidado(int n) => '[' * n + ']' * n;
    expect(jsonTooDeep(anidado(maxJsonDepth)), isFalse);
    expect(jsonTooDeep(anidado(maxJsonDepth + 1)), isTrue);
    expect(jsonTooDeep('[' * 60000 + ']' * 60000), isTrue);
    // Corchetes en string, con comillas y barras escapadas.
    expect(
        jsonTooDeep(jsonEncode([
          'EVENT',
          {'content': '[' * 5000}
        ])),
        isFalse);
    expect(jsonTooDeep(r'["\"[[[[", {"a": "}]"}]'), isFalse);
    // Cierres de más no bajan de cero ni esconden profundidad.
    expect(jsonTooDeep(']]]]' + anidado(maxJsonDepth + 1)),
        isTrue);
    // Mensajes Nostr reales: EVENT con tags y REQ con filtros.
    expect(
        jsonTooDeep(jsonEncode([
          'REQ',
          'x',
          {
            'kinds': [1],
            '#e': ['a' * 64]
          }
        ])),
        isFalse);
  });

  test('boundedJsonDecode: mismo resultado y FormatException si profundo', () {
    expect(boundedJsonDecode('{"a":[1,{"b":"[[["}]}'), {
      'a': [
        1,
        {'b': '[[['}
      ]
    });
    expect(() => boundedJsonDecode('[' * 50000 + ']' * 50000),
        throwsFormatException);
    expect(() => boundedJsonDecode('no es json'), throwsFormatException);
  });

  test('content profundo en kind 0 rechazado sin decodificar', () async {
    final dir = await Directory.systemTemp.createTemp('relay_profundo0');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.puerto}');
    final cliente = ClienteWs(ws);
    final claves = NostrKeys.generate();

    final profundo =
        Event.create(claves, kind: 0, content: '[' * 50000 + ']' * 50000);
    cliente.enviar(['EVENT', profundo.toJson()]);
    final ok = await cliente.siguiente();
    expect(ok[0], 'OK');
    expect(ok[2], isFalse, reason: '$ok');
    expect(ok[3], contains('metadata kind 0'));

    // Perfil honesto con anidamiento normal: entra igual.
    final perfil = Event.create(claves,
        kind: 0, content: '{"name":"x","extra":[[[[1]]]]}');
    cliente.enviar(['EVENT', perfil.toJson()]);
    final okPerfil = await cliente.siguiente();
    expect(okPerfil[2], isTrue, reason: '$okPerfil');

    await ws.close();
    await relay.detener();
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('mensaje profundo rechazado por WS y relay sano', () async {
    final dir = await Directory.systemTemp.createTemp('relay_profundo');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.puerto}');
    final cliente = ClienteWs(ws);

    ws.add('[' * 60000 + ']' * 60000);
    final aviso = await cliente.siguiente();
    expect(aviso[0], 'NOTICE');
    expect(aviso[1], contains('anidado'));

    // Nota honesta con corchetes en el content: entra igual.
    final claves = NostrKeys.generate();
    final nota = Event.create(claves, kind: 1, content: '[' * 5000);
    cliente.enviar(['EVENT', nota.toJson()]);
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
    almacen.close();
    await dir.delete(recursive: true);
  });
}
