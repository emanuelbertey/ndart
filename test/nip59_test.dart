/// Test NIP-59 por WebSocket: gift wrap real (rumor sin firmar
/// -> sello 13 -> wrap 1059, NIP-44 en las dos capas) que la
/// destinataria autenticada recibe y abre; efímero 21059 solo
/// en vivo a su destinataria y nunca guardado; pedir/contar
/// 21059 sin auth = auth-required; el sello 13 no se publica
/// suelto; la destinataria borra el wrap con kind 5 y no
/// resucita, un tercero no puede. Rechazos de forma sin
/// guardar. NIP-11 declara 59 (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-59: gift wrap 1059/21059, sello 13 y borrado', () async {
    final t = await levantar();
    final ana = NostrKeys.generate(); // destinataria
    final beto = NostrKeys.generate(); // remitente / tercero
    final pub = await t.conectar();
    final cliAna = await t.conectar();
    final cliBeto = await t.conectar();
    final anon = await t.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // Capas reales: rumor kind 14 sin sig, sello 13 firmado por
    // Beto cifrado para Ana, wrap 1059 de clave descartable.
    final rumor = Event.create(beto,
        kind: 14,
        content: 'hola ana, soy beto',
        createdAt: ahora,
        tags: [
          ['p', ana.publicKey]
        ]).toJson()
      ..remove('sig');
    final sello = Event.create(beto,
        kind: 13,
        content: cifrarParaNip44(jsonEncode(rumor), beto.privateKey, ana.publicKey),
        createdAt: ahora - 3600);
    Event envolver(int kind, int creado) {
      final efimera = NostrKeys.generate();
      return Event.create(efimera,
          kind: kind,
          content: cifrarParaNip44(
              jsonEncode(sello.toJson()), efimera.privateKey, ana.publicKey),
          createdAt: creado,
          tags: [
            ['p', ana.publicKey]
          ]);
    }

    final wrap = envolver(1059, ahora - 7200);
    expect((await publicar(pub, wrap))[2], isTrue);

    await autenticar(cliAna, ana);
    await autenticar(cliBeto, beto);

    // Ana lo pide y abre las dos capas hasta el rumor.
    var r = await pedir(cliAna, 'w', {
      'kinds': [1059]
    });
    expect(r.eventos.map((e) => e['id']), [wrap.id]);
    final selloAbierto = jsonDecode(descifrarDeNip44(
        r.eventos.single['content'] as String, ana.privateKey, wrap.pubkey));
    expect(selloAbierto['kind'], 13);
    expect(selloAbierto['tags'], isEmpty);
    final rumorAbierto = jsonDecode(descifrarDeNip44(
        selloAbierto['content'] as String,
        ana.privateKey,
        selloAbierto['pubkey'] as String));
    expect(rumorAbierto['kind'], 14);
    expect(rumorAbierto['content'], 'hola ana, soy beto');
    expect(rumorAbierto.containsKey('sig'), isFalse);
    print('wrap 1059 abierto: rumor 14 sin sig de Beto para Ana');

    // Beto autenticado no es destinatario: no lo ve.
    r = await pedir(cliBeto, 'w', {
      'kinds': [1059]
    });
    expect(r.eventos, isEmpty);

    // Efímero 21059: pedir/contar sin auth exige AUTH.
    r = await pedir(anon, 'e', {
      'kinds': [21059]
    });
    expect(r.eose[0], 'CLOSED');
    expect(r.eose[2], contains('auth-required'));
    anon.enviar([
      'COUNT',
      'ce',
      {
        'kinds': [21059]
      }
    ]);
    var m = await anon.siguiente();
    if (m[0] == 'AUTH') m = await anon.siguiente();
    expect(m[0], 'CLOSED');
    expect(m[2], contains('auth-required'));

    // En vivo solo a Ana; Beto suscripto no recibe nada y el
    // 21059 no queda guardado para pedirlo después.
    cliAna.enviar([
      'REQ',
      'vivo-ana',
      {
        'kinds': [21059]
      }
    ]);
    expect((await cliAna.siguiente())[0], 'EOSE');
    cliBeto.enviar([
      'REQ',
      'vivo-beto',
      {
        'kinds': [21059]
      }
    ]);
    expect((await cliBeto.siguiente())[0], 'EOSE');
    final efimero = envolver(21059, ahora - 60);
    expect((await publicar(pub, efimero))[2], isTrue);
    m = await cliAna.siguiente();
    expect(m[0], 'EVENT');
    expect((m[2] as Map)['id'], efimero.id);
    r = await pedir(cliBeto, 'nada', {
      'kinds': [1]
    });
    expect(r.eventos, isEmpty); // ni el 21059 en vivo le llegó
    cliAna.enviar(['CLOSE', 'vivo-ana']);
    cliBeto.enviar(['CLOSE', 'vivo-beto']);
    r = await pedir(cliAna, 'despues', {
      'kinds': [21059]
    });
    expect(r.eventos, isEmpty);
    print('21059 en vivo solo a Ana y no guardado');

    // Deletion: un tercero no borra el wrap de Ana; Ana sí, y
    // republicarlo no lo resucita.
    final wrap2 = envolver(1059, ahora - 7000);
    expect((await publicar(pub, wrap2))[2], isTrue);
    var ok = await publicar(
        cliBeto,
        Event.create(beto, kind: 5, content: '', tags: [
          ['e', wrap2.id],
          ['k', '1059']
        ]));
    expect(ok[2], isFalse);
    expect(ok[3], contains('NIP-09'));
    r = await pedir(cliAna, 'sigue', {
      'kinds': [1059]
    });
    expect(r.eventos.map((e) => e['id']), contains(wrap2.id));
    ok = await publicar(
        cliAna,
        Event.create(ana, kind: 5, content: '', tags: [
          ['e', wrap2.id],
          ['k', '1059']
        ]));
    expect(ok[2], isTrue);
    r = await pedir(cliAna, 'borrado', {
      'kinds': [1059]
    });
    expect(r.eventos.map((e) => e['id']), [wrap.id]);
    ok = await publicar(pub, wrap2);
    expect(ok[2], isFalse);
    print('Ana borró su wrap con kind 5 y no resucita');

    // Rechazos de forma: ninguno se guarda.
    final payload = wrap.content;
    final version1 = base64.encode([1, ...List.filled(98, 0)]);
    final rellenoRoto = base64.encode([2, ...List.filled(99, 0)]);
    final invalidos = <(String, Event)>[
      (
        'sello con tags',
        Event.create(beto, kind: 13, content: payload, tags: [
          ['p', ana.publicKey]
        ])
      ),
      ('sello suelto', sello),
      (
        'wrap sin p',
        Event.create(NostrKeys.generate(), kind: 1059, content: payload)
      ),
      (
        'p roto',
        Event.create(NostrKeys.generate(),
            kind: 1059,
            content: payload,
            tags: [
              ['p', 'xyz']
            ])
      ),
      (
        'p repetido',
        Event.create(NostrKeys.generate(),
            kind: 1059,
            content: payload,
            tags: [
              ['p', ana.publicKey],
              ['p', ana.publicKey]
            ])
      ),
      (
        'hint roto',
        Event.create(NostrKeys.generate(),
            kind: 1059,
            content: payload,
            tags: [
              ['p', ana.publicKey, 'https://relay.example.com']
            ])
      ),
      (
        'content plano',
        Event.create(NostrKeys.generate(),
            kind: 1059,
            content: 'cifrado',
            tags: [
              ['p', ana.publicKey]
            ])
      ),
      (
        'payload versión 1',
        Event.create(NostrKeys.generate(),
            kind: 1059,
            content: version1,
            tags: [
              ['p', ana.publicKey]
            ])
      ),
      (
        'relleno imposible',
        Event.create(NostrKeys.generate(),
            kind: 1059,
            content: rellenoRoto,
            tags: [
              ['p', ana.publicKey]
            ])
      ),
      (
        '21059 sin p',
        Event.create(NostrKeys.generate(), kind: 21059, content: payload)
      ),
    ];
    for (final (nombre, evento) in invalidos) {
      final okI = await publicar(pub, evento);
      expect(okI[2], isFalse, reason: nombre);
      expect(okI[3], contains('NIP-59'), reason: nombre);
      print('  rechazo $nombre: ${okI[3]}');
    }
    r = await pedir(cliAna, 'final', {
      'kinds': [1059, 21059]
    });
    expect(r.eventos.map((e) => e['id']), [wrap.id]);

    final nips = (await t.info11())['supported_nips'] as List;
    print('supported_nips: $nips');
    expect(nips, contains(59));
    expect(nips, contains(65));
    expect(nips, contains(66));
    await t.cerrar();
  });
}
