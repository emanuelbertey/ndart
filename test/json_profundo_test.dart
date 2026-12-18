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
    expect(jsonTooDeep(']]]]' + anidado(maxJsonDepth + 1)), isTrue);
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

  test('jsonTooDeep: mismo resultado que el escaneo carácter a carácter', () {
    // Reference: the original walk, kept here so the indexOf
    // string skip in limits.dart cannot drift from it.
    bool referencia(String text) {
      var depth = 0;
      var inString = false;
      var escaped = false;
      for (var i = 0; i < text.length; i++) {
        final c = text.codeUnitAt(i);
        if (inString) {
          if (escaped) {
            escaped = false;
          } else if (c == 0x5C) {
            escaped = true;
          } else if (c == 0x22) {
            inString = false;
          }
        } else if (c == 0x22) {
          inString = true;
        } else if (c == 0x5B || c == 0x7B) {
          if (++depth > maxJsonDepth) return true;
        } else if (c == 0x5D || c == 0x7D) {
          if (depth > 0) depth--;
        }
      }
      return false;
    }

    // Deterministic pseudo-random strings over the alphabet
    // that matters (brackets, quotes, backslashes).
    var seed = 42;
    int next(int m) {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      return seed % m;
    }

    const alpha = ['[', ']', '{', '}', '"', '\\', 'a', ':', ',', ' '];
    for (var t = 0; t < 20000; t++) {
      final s =
          [for (var i = 0; i < next(90); i++) alpha[next(alpha.length)]].join();
      expect(jsonTooDeep(s), referencia(s), reason: s);
    }
    // Backslash runs before the closing quote, both parities,
    // and an unterminated string swallowing deep brackets.
    for (var bs = 0; bs < 8; bs++) {
      final s = '"${'\\' * bs}"${'[' * (maxJsonDepth + 1)}';
      expect(jsonTooDeep(s), referencia(s), reason: '$bs barras');
    }
    expect(jsonTooDeep('"sin cerrar ${'[' * 100}'), isFalse);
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
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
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
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });

  test('mensaje profundo rechazado por WS y relay sano', () async {
    final dir = await Directory.systemTemp.createTemp('relay_profundo');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.listen(port: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.port}');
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
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });
}
