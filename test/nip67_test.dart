/// NIP-67: EOSE con pista more/auth; completo va EOSE de 2
/// elementos (sin finish, parsers estrictos NIP-01); auth
/// exige AUTH antes.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-67 completo sin pista y more', () async {
    final t = await levantar();
    final yo = NostrKeys.generate();
    final cli = await t.conectar();
    for (var i = 0; i < 3; i++) {
      await publicar(cli, Event.create(yo, kind: 1, content: 'n$i'));
    }
    var r = await pedir(cli, 'a', {
      'kinds': [1]
    });
    expect(r.eventos, hasLength(3));
    expect(r.eose, hasLength(2),
        reason: 'completo: EOSE NIP-01 de 2 elementos');
    r = await pedir(cli, 'b', {
      'kinds': [1],
      'limit': 2
    });
    expect(r.eventos, hasLength(2));
    expect(r.eose[2], contains('more'));
    expect((await t.info11())['supported_nips'], contains(67));
    await t.close();
  });

  test('NIP-67 mixto publico+privado: auth con AUTH antes del EOSE', () async {
    final t = await levantar();
    final ana = NostrKeys.generate();
    final envoltorio = NostrKeys.generate();
    final cli = await t.conectar();
    await publicar(
        cli,
        Event.create(envoltorio,
            kind: 1059,
            content:
                'AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
            tags: [
              ['p', ana.publicKey]
            ]));
    // Filtro mixto anónimo: ve lo público, no el 1059, EOSE
    // trae auth y el AUTH llegó antes (pedir lo salta, acá lo
    // verificamos crudo).
    cli.enviar([
      'REQ',
      's',
      {
        'kinds': [1, 1059]
      }
    ]);
    final m1 = await cli.siguiente();
    expect(m1[0], 'AUTH');
    final m2 = await cli.siguiente();
    expect(m2[0], 'EOSE');
    expect(m2[2], contains('auth'));
    await t.close();
  });

  test('NIP-67 kinds[1] con wraps guardados no pide AUTH', () async {
    // Regresión de velocidad: la pista auth se calculaba en todo
    // REQ anónimo juntando todos los destinatarios 1059; un
    // filtro que no puede matchear 1059 no debe dispararla.
    final t = await levantar();
    final ana = NostrKeys.generate();
    final envoltorio = NostrKeys.generate();
    final cli = await t.conectar();
    await publicar(
        cli,
        Event.create(envoltorio,
            kind: 1059,
            content:
                'AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
            tags: [
              ['p', ana.publicKey]
            ]));
    cli.enviar([
      'REQ',
      's',
      {
        'kinds': [1]
      }
    ]);
    final m = await cli.siguiente();
    expect(m[0], 'EOSE');
    expect(m, hasLength(2));
    await t.close();
  });

  test('NIP-67 amplio anonimo sin desafio AUTH ni pista auth', () async {
    // Regresión auditoría nostr.watch: un REQ amplio ({limit:1})
    // recibía AUTH + EOSE auth por los 1059 guardados y la
    // herramienta clasificaba el relay como auth-required,
    // salteando el resto de suites. Lo público se sirve en
    // silencio; la pista auth es opcional en NIP-67.
    final t = await levantar();
    final ana = NostrKeys.generate();
    final envoltorio = NostrKeys.generate();
    final cli = await t.conectar();
    await publicar(
        cli,
        Event.create(envoltorio,
            kind: 1059,
            content:
                'AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
            tags: [
              ['p', ana.publicKey]
            ]));
    await publicar(cli, Event.create(ana, kind: 1, content: 'publica'));
    cli.enviar([
      'REQ',
      's',
      {'limit': 1}
    ]);
    final m1 = await cli.siguiente();
    expect(m1[0], 'EVENT', reason: 'sin AUTH previo en REQ amplio');
    final m2 = await cli.siguiente();
    expect(m2[0], 'EOSE');
    expect(m2.length < 3 || !(m2[2] as List).contains('auth'), isTrue);
    await t.close();
  });
}
