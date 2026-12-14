/// Test NIP-25 reacciones por WebSocket: like `+`, dislike `-` y
/// emoji custom `:shortcode:` a una nota (e/p/k), reacción a
/// direccionable con tag `a`, externa kind 17 con k/i, difusión
/// en vivo por `#e`, REQ `#e`/`#a`/`#i` y rechazos (kind 7 sin e,
/// e/p/k/a rotos, shortcode sin tag emoji, kind 17 sin i).
/// NIP-11 declara 25.
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-25: reacciones kind 7 y externa kind 17', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final carla = ClavesNostr.generar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final lector = await rt.conectar();

    final nota = Evento.crear(ana,
        kind: 1, content: 'mate amargo para todos', createdAt: ahora);
    expect((await publicar(cAna, nota))[2], isTrue);

    // Lector suscrito a reacciones a la nota: queda vivo.
    lector.enviar([
      'REQ',
      'reacciones',
      {
        'kinds': [7],
        '#e': [nota.id]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    Evento reaccion(ClavesNostr quien, String contenido, int dt,
            {List<List<String>> extra = const []}) =>
        Evento.crear(quien,
            kind: 7,
            content: contenido,
            tags: [
              ['e', nota.id, '', ana.publica],
              ['p', ana.publica],
              ['k', '1'],
              ...extra,
            ],
            createdAt: ahora + dt);

    final like = reaccion(beto, '+', 1);
    expect((await publicar(cBeto, like))[2], isTrue);
    final vivo = await lector.siguiente();
    print('en vivo #e: ${vivo[0]} ${vivo[2]['content']}');
    expect(vivo[2]['id'], like.id);

    final dislike = reaccion(carla, '-', 2);
    expect((await publicar(await rt.conectar(), dislike))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], dislike.id);

    final custom = reaccion(beto, ':mate:', 3, extra: [
      ['emoji', 'mate', 'https://ejemplo.test/mate.png']
    ]);
    expect((await publicar(cBeto, custom))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], custom.id);
    lector.enviar(['CLOSE', 'reacciones']);

    // Direccionable kind 30023: reacción con a + e.
    final articulo = Evento.crear(ana,
        kind: 30023,
        content: '# Mate',
        tags: [
          ['d', 'mate']
        ],
        createdAt: ahora + 4);
    expect((await publicar(cAna, articulo))[2], isTrue);
    final coord = '30023:${ana.publica}:mate';
    final aArticulo = Evento.crear(beto,
        kind: 7,
        content: '🧉',
        tags: [
          ['e', articulo.id],
          ['a', coord],
          ['p', ana.publica],
          ['k', '30023'],
        ],
        createdAt: ahora + 5);
    expect((await publicar(cBeto, aArticulo))[2], isTrue);

    // Externa kind 17: k tipo + i identificador (NIP-73).
    final externa = Evento.crear(carla,
        kind: 17,
        content: '⭐',
        tags: [
          ['k', 'web'],
          ['i', 'https://ejemplo.test/mate'],
        ],
        createdAt: ahora + 6);
    expect((await publicar(await rt.conectar(), externa))[2], isTrue);

    // REQ #e trae las tres a la nota; #a la del artículo; #i la externa.
    var r = await pedir(lector, 'q-e', {
      'kinds': [7],
      '#e': [nota.id]
    });
    print('reacciones a la nota: '
        '${r.eventos.map((e) => e['content']).toList()}');
    expect(r.eventos.map((e) => e['id']).toSet(),
        {like.id, dislike.id, custom.id});
    r = await pedir(lector, 'q-a', {
      'kinds': [7],
      '#a': [coord]
    });
    expect(r.eventos.map((e) => e['id']), [aArticulo.id]);
    r = await pedir(lector, 'q-i', {
      'kinds': [17],
      '#i': ['https://ejemplo.test/mate']
    });
    expect(r.eventos.map((e) => e['id']), [externa.id]);

    // Rechazos: no se guardan (OK false invalid ... NIP-25).
    final rotas = <Evento>[
      Evento.crear(beto, kind: 7, content: '+', createdAt: ahora + 7),
      Evento.crear(beto,
          kind: 7,
          content: '+',
          tags: [
            ['e', 'no-hex']
          ],
          createdAt: ahora + 8),
      Evento.crear(beto,
          kind: 7,
          content: '+',
          tags: [
            ['e', nota.id],
            ['p', 'no-hex']
          ],
          createdAt: ahora + 9),
      Evento.crear(beto,
          kind: 7,
          content: '+',
          tags: [
            ['e', nota.id],
            ['k', 'uno']
          ],
          createdAt: ahora + 10),
      Evento.crear(beto,
          kind: 7,
          content: '+',
          tags: [
            ['e', nota.id],
            ['a', 'sin-coordenada']
          ],
          createdAt: ahora + 11),
      Evento.crear(beto,
          kind: 7,
          content: ':mate:',
          tags: [
            ['e', nota.id]
          ],
          createdAt: ahora + 12),
      Evento.crear(beto,
          kind: 17,
          content: '+',
          tags: [
            ['k', 'web']
          ],
          createdAt: ahora + 13),
    ];
    for (final rota in rotas) {
      final ok = await publicar(cBeto, rota);
      print('rechazada kind ${rota.kind}: $ok');
      expect(ok[2], isFalse);
      expect(ok[3], contains('NIP-25'));
    }
    r = await pedir(lector, 'q-todas', {
      'kinds': [7, 17]
    });
    expect(r.eventos, hasLength(5),
        reason: 'solo las 5 reacciones válidas quedaron guardadas');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(25));
  });
}
