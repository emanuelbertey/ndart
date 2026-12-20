/// Firmas secundarias al pool de isolates: token de
/// delegación NIP-26 y evento embebido (repost NIP-18) ya
/// no se verifican sincrónicos en el hilo principal cuando
/// la basura varía por EVENT (banco/bench_firma_secundaria.py).
/// Con la cola del pool en 0 y un trabajador, la firma de
/// afuera ocupa el único lugar y la secundaria no entra:
/// el rechazo es `rate-limited`, no el motivo del
/// validador — eso prueba que la secundaria va al pool.
/// Con pool normal la semántica es la de siempre.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndart/sqlite_store.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/delegation.dart';
import 'package:ndart/event.dart';
import 'package:ndart/relay.dart';
import 'package:test/test.dart';

import 'cliente_ws.dart';

String _basura(String semilla) =>
    sha256.convert(utf8.encode(semilla)).toString() * 2;

Future<ClienteWs> _levantar(
    {required int trabajadores, required int cola}) async {
  final dir = await Directory.systemTemp.createTemp('firma_secundaria');
  final almacen = SqliteStore.open('${dir.path}/relay.db');
  final relay = RelayNostr(almacen,
      wsWorkers: 1,
      verificationWorkers: trabajadores,
      verificationQueueCap: cola);
  await relay.listen(port: 0);
  addTearDown(() async {
    await relay.stop();
    almacen.close();
    await dir.delete(recursive: true);
  });
  return ClienteWs(await WebSocket.connect('ws://127.0.0.1:${relay.port}'));
}

Event _delegadaBasura(String semilla) {
  final delegado = NostrKeys.generate();
  final delegante = NostrKeys.generate();
  return Event.create(delegado, kind: 1, content: 'delegada $semilla', tags: [
    ['delegation', delegante.publicKey, 'kind=1', _basura(semilla)]
  ]);
}

Event _repostBasura(String semilla) {
  final autor = NostrKeys.generate();
  final interno = NostrKeys.generate();
  final nota = Event.create(interno, kind: 1, content: 'interna $semilla');
  final embebido = Event(
      id: nota.id,
      pubkey: nota.pubkey,
      createdAt: nota.createdAt,
      kind: nota.kind,
      tags: nota.tags,
      content: nota.content,
      sig: _basura('embebido-$semilla'));
  return Event.create(autor,
      kind: 6,
      content: jsonEncode(embebido.toJson()),
      tags: [
        ['e', nota.id],
        ['p', interno.publicKey],
      ]);
}

void main() {
  test('secundaria sin lugar en el pool: rate-limited, no sincrónica',
      () async {
    final c = await _levantar(trabajadores: 1, cola: 0);
    for (final evento in [
      _delegadaBasura('cola-token'),
      _repostBasura('cola-repost'),
    ]) {
      c.enviar(['EVENT', evento.toJson()]);
      final ok = await c.siguiente();
      expect(ok[0], 'OK');
      expect(ok[2], isFalse);
      expect(ok[3], startsWith('rate-limited: cola de verificación'));
    }
  });

  test('con pool normal la semántica no cambia', () async {
    final c = await _levantar(trabajadores: 2, cola: 64);
    final delegado = NostrKeys.generate();
    final delegante = NostrKeys.generate();
    final buena = Event.create(delegado,
        kind: 1,
        content: 'delegada buena',
        tags: [delegationTag(delegante, delegado.publicKey, 'kind=1')]);
    c.enviar(['EVENT', buena.toJson()]);
    var ok = await c.siguiente();
    expect(ok[2], isTrue, reason: '$ok');

    final mala = _delegadaBasura('token-malo');
    c.enviar(['EVENT', mala.toJson()]);
    ok = await c.siguiente();
    expect(ok[2], isFalse);
    expect(ok[3], contains('token de delegación no verifica'));

    final autor = NostrKeys.generate();
    final interno = NostrKeys.generate();
    final nota = Event.create(interno, kind: 1, content: 'para repostear');
    final repost =
        Event.create(autor, kind: 6, content: jsonEncode(nota.toJson()), tags: [
      ['e', nota.id],
      ['p', interno.publicKey],
    ]);
    c.enviar(['EVENT', repost.toJson()]);
    ok = await c.siguiente();
    expect(ok[2], isTrue, reason: '$ok');

    final repostMalo = _repostBasura('repost-malo');
    c.enviar(['EVENT', repostMalo.toJson()]);
    ok = await c.siguiente();
    expect(ok[2], isFalse);
    expect(ok[3], contains('embebido en el repost no verifica'));
  });
}
