/// Test NIP-09 por WebSocket: borrado kind 5 por tag `e` y por
/// coordenada `a`, rechazo a borrar lo ajeno y a re-publicar lo
/// borrado, y versión nueva de un direccionable tras el borrado.
import 'dart:io';

import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

void main() {
  test('NIP-09: borrar por e y por a, solo el autor, sin resurrección',
      () async {
    final dir = await Directory.systemTemp.createTemp('relay_nip09_test');
    final almacen = SqliteStore.open('${dir.path}/relay.db');
    final relay = RelayNostr(almacen);
    await relay.escuchar(puerto: 0);
    final ws = await WebSocket.connect('ws://127.0.0.1:${relay.puerto}');
    final cliente = ClienteWs(ws);
    final autor = NostrKeys.generate();
    final otro = NostrKeys.generate();
    final t0 = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var sub = 0;

    Future<List<dynamic>> publicar(Event e) async {
      cliente.enviar(['EVENT', e.toJson()]);
      final ok = await cliente.siguiente();
      print('OK ${e.kind} -> $ok');
      expect(ok[0], 'OK');
      expect(ok[1], e.id);
      return ok;
    }

    Future<List<String>> pedirIds(Map<String, dynamic> filtro) async {
      final id = 'sub${sub++}';
      cliente.enviar(['REQ', id, filtro]);
      final ids = <String>[];
      while (true) {
        final m = await cliente.siguiente();
        if (m[0] == 'EOSE') break;
        expect(m[0], 'EVENT');
        ids.add((m[2] as Map)['id'] as String);
      }
      cliente.enviar(['CLOSE', id]);
      return ids;
    }

    // Nota kind 1 del autor.
    final nota =
        Event.create(autor, kind: 1, content: 'borrame', createdAt: t0);
    expect((await publicar(nota))[2], isTrue);
    expect(
        await pedirIds({
          'kinds': [1]
        }),
        [nota.id]);

    // Otro autor no puede borrarla: OK falso y la nota sigue.
    final borradoAjeno = Event.create(otro,
        kind: 5,
        content: 'no es mía',
        tags: [
          ['e', nota.id],
          ['k', '1'],
        ],
        createdAt: t0 + 1);
    final okAjeno = await publicar(borradoAjeno);
    expect(okAjeno[2], isFalse);
    expect(okAjeno[3], contains('otro autor'));
    expect(
        await pedirIds({
          'kinds': [1]
        }),
        [nota.id]);

    // El autor la borra: desaparece de REQ, el kind 5 queda guardado.
    final borrado = Event.create(autor,
        kind: 5,
        content: 'me arrepentí',
        tags: [
          ['e', nota.id],
          ['k', '1'],
        ],
        createdAt: t0 + 2);
    expect((await publicar(borrado))[2], isTrue);
    expect(
        await pedirIds({
          'kinds': [1]
        }),
        isEmpty);
    expect(
        await pedirIds({
          'kinds': [5]
        }),
        [borrado.id]);

    // Re-publicar lo borrado: bloqueado.
    final okResucitada = await publicar(nota);
    expect(okResucitada[2], isFalse);
    expect(okResucitada[3], startsWith('blocked:'));

    // Direccionable kind 30023 borrado por coordenada `a`.
    final articuloV1 = Event.create(autor,
        kind: 30023,
        content: 'versión 1',
        tags: [
          ['d', 'articulo'],
        ],
        createdAt: t0 + 3);
    expect((await publicar(articuloV1))[2], isTrue);
    final deletionByCoordinate = Event.create(autor,
        kind: 5,
        content: '',
        tags: [
          ['a', '30023:${autor.publicKey}:articulo'],
        ],
        createdAt: t0 + 4);
    expect((await publicar(deletionByCoordinate))[2], isTrue);
    expect(
        await pedirIds({
          'kinds': [30023]
        }),
        isEmpty);
    // La v1 (anterior al borrado) no resucita...
    expect((await publicar(articuloV1))[2], isFalse);
    // ...pero una v2 posterior al borrado sí entra.
    final articuloV2 = Event.create(autor,
        kind: 30023,
        content: 'versión 2',
        tags: [
          ['d', 'articulo'],
        ],
        createdAt: t0 + 5);
    expect((await publicar(articuloV2))[2], isTrue);
    expect(
        await pedirIds({
          'kinds': [30023]
        }),
        [articuloV2.id]);

    // Deletion anticipado: el kind 5 llega antes que la nota.
    final notaFutura =
        Event.create(autor, kind: 1, content: 'nunca', createdAt: t0 + 6);
    final borradoPrevio = Event.create(autor,
        kind: 5,
        content: '',
        tags: [
          ['e', notaFutura.id],
        ],
        createdAt: t0 + 7);
    expect((await publicar(borradoPrevio))[2], isTrue);
    final okFutura = await publicar(notaFutura);
    expect(okFutura[2], isFalse);
    expect(okFutura[3], startsWith('blocked:'));
    expect(
        await pedirIds({
          'kinds': [1]
        }),
        isEmpty);

    await ws.close();
    await relay.detener();
    almacen.close();
    await dir.delete(recursive: true);
  });
}
