/// Test NIP-23 artículos por WebSocket: kind 30023 con d/title/
/// summary/published_at/t, edición que reemplaza por autor+d,
/// versión vieja que no pisa, mismo d de otro autor coexiste,
/// borrador 30024, REQ #d/#t/authors, difusión en vivo y rechazos
/// (sin d, d duplicado, published_at roto, image no http, t vacío).
/// NIP-11 declara 23.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-23: artículo 30023 editable y borrador 30024', () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final lector = await rt.conectar();

    lector.enviar([
      'REQ',
      'articulos',
      {
        'kinds': [30023],
        '#t': ['mate']
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    Event articulo(NostrKeys quien, String contenido, int dt,
            {String d = 'mate-amargo', List<List<String>> extra = const []}) =>
        Event.create(quien,
            kind: 30023,
            content: contenido,
            tags: [
              ['d', d],
              ['title', 'El mate amargo'],
              ['summary', 'Guía breve'],
              ['published_at', '$ahora'],
              ['t', 'mate'],
              ['t', 'uruguay'],
              ...extra,
            ],
            createdAt: ahora + dt);

    final v1 = articulo(ana, '# Mate\n\nPrimera versión.', 0);
    expect((await publicar(cAna, v1))[2], isTrue);
    final vivo = await lector.siguiente();
    print('en vivo #t=mate: ${vivo[2]['content']}');
    expect(vivo[2]['id'], v1.id);

    // Edición: mismo autor + mismo d, más nueva, reemplaza.
    final v2 = articulo(ana, '# Mate\n\nSegunda versión corregida.', 10);
    expect((await publicar(cAna, v2))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], v2.id);
    lector.enviar(['CLOSE', 'articulos']);

    // Versión vieja del mismo d: no pisa a la vigente.
    final vieja = articulo(ana, '# Mate\n\nVersión vieja tardía.', 5);
    final okVieja = await publicar(cAna, vieja);
    print('versión vieja: $okVieja');
    expect(okVieja[3], contains('duplicate'));

    // Mismo d, otro autor: coexiste (la coordenada incluye pubkey).
    final deBeto = articulo(beto, '# Mate de Beto', 11);
    expect((await publicar(await rt.conectar(), deBeto))[2], isTrue);

    // Borrador 30024 de Ana con otro d.
    final borrador = Event.create(ana,
        kind: 30024,
        content: 'contenido-cifrado-por-el-cliente',
        tags: [
          ['d', 'borrador-mate'],
          ['title', 'Borrador'],
        ],
        createdAt: ahora + 12);
    expect((await publicar(cAna, borrador))[2], isTrue);

    var r = await pedir(lector, 'q-d', {
      'kinds': [30023],
      '#d': ['mate-amargo']
    });
    print('#d=mate-amargo: '
        '${r.eventos.map((e) => e['content']).toList()}');
    expect(r.eventos.map((e) => e['id']).toSet(), {v2.id, deBeto.id},
        reason: 'solo la última versión de Ana y la de Beto');
    final vigente = r.eventos.firstWhere((e) => e['id'] == v2.id);
    expect(vigente['tags'], contains(equals(['title', 'El mate amargo'])));
    expect(vigente['tags'], contains(equals(['published_at', '$ahora'])));

    r = await pedir(lector, 'q-autora', {
      'kinds': [30023],
      'authors': [ana.publicKey],
      '#t': ['uruguay']
    });
    expect(r.eventos.map((e) => e['id']), [v2.id]);

    r = await pedir(lector, 'q-borrador', {
      'kinds': [30024],
      '#d': ['borrador-mate']
    });
    expect(r.eventos.map((e) => e['id']), [borrador.id]);

    final rotos = <Event>[
      Event.create(ana, kind: 30023, content: '# Sin d', createdAt: ahora + 20),
      Event.create(ana,
          kind: 30023,
          content: '# Dos d',
          tags: [
            ['d', 'uno'],
            ['d', 'dos'],
          ],
          createdAt: ahora + 21),
      articulo(ana, '# Fecha rota', 22, d: 'fecha', extra: [
        ['published_at', 'ayer']
      ]),
      articulo(ana, '# Imagen rota', 23, d: 'imagen', extra: [
        ['image', 'ftp://ejemplo.test/x.png']
      ]),
      Event.create(ana,
          kind: 30023,
          content: '# Tema vacío',
          tags: [
            ['d', 'tema'],
            ['t', ''],
          ],
          createdAt: ahora + 24),
      Event.create(ana,
          kind: 30024,
          content: '   ',
          tags: [
            ['d', 'vacio']
          ],
          createdAt: ahora + 25),
    ];
    // published_at duplicado también es rechazo: el helper ya pone uno.
    for (final roto in rotos) {
      final ok = await publicar(cAna, roto);
      print('rechazado kind ${roto.kind}: $ok');
      expect(ok[2], isFalse);
      expect(ok[3], contains('NIP-23'));
    }

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(23));
  });
}
