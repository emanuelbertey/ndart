/// Test NIP-51 listas por WebSocket: mute list 10000 reemplazable
/// con ítems públicos p/t/word/e y privados cifrados en content,
/// sets direccionables 30003/30000 que coexisten por `d` y se
/// reemplazan solo en su `d`, kind mute set 30007 con d=kind,
/// DM relays 10050, difusión en vivo por `#d`, y rechazos de
/// forma (set sin d, d duplicado, ítem fuera de lugar, p no hex,
/// relay no ws, word en mayúsculas, privados en texto plano,
/// emoji sin URL). NIP-11 declara 51.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-51: listas estándar, sets y rechazos de forma', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cLector = await rt.conectar();

    final nota = Event.create(beto,
        kind: 1, content: 'nota guardable', createdAt: ahora);
    final cBeto = await rt.conectar();
    expect((await publicar(cBeto, nota))[2], isTrue);

    // Mute list con ítems públicos y privados cifrados (blob opaco
    // para el relay, como el ciphertext NIP-44 real).
    final mute1 = Event.create(ana,
        kind: 10000,
        content: 'QmxvYiBjaWZyYWRvIE5JUC00NA==',
        tags: [
          ['p', beto.publicKey],
          ['t', 'spam'],
          ['word', 'cripto'],
          ['e', nota.id],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cAna, mute1))[2], isTrue);

    // Reemplazable: la nueva pisa a la vieja, queda solo una.
    final mute2 = Event.create(ana,
        kind: 10000,
        content: '',
        tags: [
          ['t', 'spam']
        ],
        createdAt: ahora + 2);
    expect((await publicar(cAna, mute2))[2], isTrue);
    var r = await pedir(cLector, 'q-mute', {
      'authors': [ana.publicKey],
      'kinds': [10000]
    });
    expect(r.eventos.map((e) => e['id']), [mute2.id]);

    // DM relays 10050 con URLs ws(s).
    final dmRelays = Event.create(ana,
        kind: 10050,
        content: '',
        tags: [
          ['relay', 'wss://relay.example.com'],
          ['relay', 'ws://127.0.0.1:7777'],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cAna, dmRelays))[2], isTrue);

    // Sets: dos bookmark sets coexisten por d; actualizar uno no
    // toca al otro.
    final coordArticulo = '30023:${carla.publicKey}:mate';
    final lecturas1 = Event.create(ana,
        kind: 30003,
        content: '',
        tags: [
          ['d', 'lecturas'],
          ['title', 'Para leer'],
          ['e', nota.id],
          ['a', coordArticulo],
        ],
        createdAt: ahora + 4);
    final otros = Event.create(ana,
        kind: 30003,
        content: '',
        tags: [
          ['d', 'otros'],
          ['e', nota.id],
        ],
        createdAt: ahora + 5);
    expect((await publicar(cAna, lecturas1))[2], isTrue);
    expect((await publicar(cAna, otros))[2], isTrue);
    final lecturas2 = Event.create(ana,
        kind: 30003,
        content: '',
        tags: [
          ['d', 'lecturas'],
          ['title', 'Para leer ya'],
          ['a', coordArticulo],
        ],
        createdAt: ahora + 6);
    expect((await publicar(cAna, lecturas2))[2], isTrue);
    r = await pedir(cLector, 'q-sets', {
      'authors': [ana.publicKey],
      'kinds': [30003]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {lecturas2.id, otros.id});
    r = await pedir(cLector, 'q-lecturas', {
      'kinds': [30003],
      '#d': ['lecturas']
    });
    expect(r.eventos.map((e) => e['id']), [lecturas2.id]);

    // En vivo: suscripción al follow set por #d antes de publicarlo.
    cLector.enviar([
      'REQ',
      'amigos',
      {
        'kinds': [30000],
        '#d': ['amigos']
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');
    final amigos = Event.create(ana,
        kind: 30000,
        content: '',
        tags: [
          ['d', 'amigos'],
          ['title', 'Amigos'],
          ['p', beto.publicKey],
          ['p', carla.publicKey],
        ],
        createdAt: ahora + 7);
    expect((await publicar(cAna, amigos))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[1], 'amigos');
    expect(vivo[2]['id'], amigos.id);
    cLector.enviar(['CLOSE', 'amigos']);

    // Kind mute set: d es el kind silenciado.
    final muteKind = Event.create(ana,
        kind: 30007,
        content: '',
        tags: [
          ['d', '1'],
          ['p', beto.publicKey],
        ],
        createdAt: ahora + 8);
    expect((await publicar(cAna, muteKind))[2], isTrue);

    // Rechazos de forma: OK false y no se guardan.
    Future<void> rechaza(Event e, String porque) async {
      final ok = await publicar(cAna, e);
      print('rechazado ($porque): ${ok[3]}');
      expect(ok[2], isFalse, reason: porque);
      expect(ok[3], contains('NIP-51'), reason: porque);
    }

    var t = ahora + 10;
    await rechaza(
        Event.create(ana,
            kind: 30000,
            content: '',
            tags: [
              ['p', beto.publicKey]
            ],
            createdAt: t++),
        'set sin d');
    await rechaza(
        Event.create(ana,
            kind: 30000,
            content: '',
            tags: [
              ['d', 'uno'],
              ['d', 'dos'],
              ['p', beto.publicKey],
            ],
            createdAt: t++),
        'set con d duplicado');
    await rechaza(
        Event.create(ana,
            kind: 30007,
            content: '',
            tags: [
              ['d', 'notas'],
              ['p', beto.publicKey],
            ],
            createdAt: t++),
        'kind mute set con d no numérico');
    await rechaza(
        Event.create(ana,
            kind: 10000,
            content: '',
            tags: [
              ['relay', 'wss://relay.example.com']
            ],
            createdAt: t++),
        'mute list con ítem relay');
    await rechaza(
        Event.create(ana,
            kind: 10003,
            content: '',
            tags: [
              ['p', beto.publicKey]
            ],
            createdAt: t++),
        'bookmarks con ítem p');
    await rechaza(
        Event.create(ana,
            kind: 10000,
            content: '',
            tags: [
              ['p', 'no-es-hex']
            ],
            createdAt: t++),
        'p no hex');
    await rechaza(
        Event.create(ana,
            kind: 30002,
            content: '',
            tags: [
              ['d', 'mis-relays'],
              ['relay', 'https://relay.example.com'],
            ],
            createdAt: t++),
        'relay set con URL https');
    await rechaza(
        Event.create(ana,
            kind: 10000,
            content: '',
            tags: [
              ['word', 'CRIPTO']
            ],
            createdAt: t++),
        'word en mayúsculas');
    await rechaza(
        Event.create(ana,
            kind: 10000,
            content: '[["p","${beto.publicKey}"]]',
            tags: const [],
            createdAt: t++),
        'privados en texto plano');
    await rechaza(
        Event.create(ana,
            kind: 30030,
            content: '',
            tags: [
              ['d', 'mates'],
              ['emoji', 'mate'],
            ],
            createdAt: t++),
        'emoji sin URL');
    await rechaza(
        Event.create(ana,
            kind: 30003,
            content: '',
            tags: [
              ['d', 'roto'],
              ['a', '30023:nohex:mate'],
            ],
            createdAt: t++),
        'coordenada a inválida');

    // Nada de lo rechazado quedó guardado: la mute vigente sigue
    // siendo mute2 y no hay set 30002/30030.
    r = await pedir(cLector, 'q-final', {
      'authors': [ana.publicKey],
      'kinds': [10000, 30002, 30030]
    });
    expect(r.eventos.map((e) => e['id']), [mute2.id]);

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(51));
    // NIP-65 sigue excluido: ni declarado.
    expect(info['supported_nips'], contains(65));
  });
}
