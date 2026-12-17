/// Test NIP-22 comentarios por WebSocket: comentario de primer
/// nivel sobre artículo kind 30023 (raíz A/K/P = padre a/k/p),
/// respuesta a ese comentario (raíz A, padre e/k=1111/p), comentario
/// sobre URL externa (I/K=web = i/k, sin autor), difusión en vivo
/// por `#A`, REQ `#A` (hilo completo), `#e` (respuestas directas) e
/// `#I`, y rechazos sin guardar (sin raíz, sin K/k, kind 1, K que
/// no coincide con la coordenada, P que no es el autor, padre
/// distinto de la raíz sin ser 1111, externo con K numérico, vacío).
/// NIP-11 declara 22.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-22: comentarios kind 1111 raíz/padre', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final lector = await rt.conectar();

    final articulo = Event.create(ana,
        kind: 30023,
        content: '# Mate',
        tags: [
          ['d', 'mate']
        ],
        createdAt: ahora);
    expect((await publicar(cAna, articulo))[2], isTrue);
    final coord = '30023:${ana.publicKey}:mate';

    // Lector suscrito al hilo del artículo por raíz #A: queda vivo.
    lector.enviar([
      'REQ',
      'hilo',
      {
        'kinds': [1111],
        '#A': [coord]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    // Primer nivel: raíz y padre son el artículo.
    final primero = Event.create(beto,
        kind: 1111,
        content: 'buen artículo',
        tags: [
          ['A', coord],
          ['K', '30023'],
          ['P', ana.publicKey],
          ['a', coord],
          ['k', '30023'],
          ['p', ana.publicKey],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, primero))[2], isTrue);
    final vivo = await lector.siguiente();
    print('en vivo #A: ${vivo[0]} ${vivo[2]['content']}');
    expect(vivo[2]['id'], primero.id);

    // Respuesta: raíz sigue el artículo, padre es el comentario.
    final respuesta = Event.create(carla,
        kind: 1111,
        content: 'coincido',
        tags: [
          ['A', coord],
          ['K', '30023'],
          ['P', ana.publicKey],
          ['e', primero.id, '', beto.publicKey],
          ['k', '1111'],
          ['p', beto.publicKey],
        ],
        createdAt: ahora + 2);
    expect((await publicar(await rt.conectar(), respuesta))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], respuesta.id);
    lector.enviar(['CLOSE', 'hilo']);

    // Externo: URL con I/K=web = i/k, sin P/p.
    final externo = Event.create(beto,
        kind: 1111,
        content: 'qué buena página',
        tags: [
          ['I', 'https://ejemplo.test/mate'],
          ['K', 'web'],
          ['i', 'https://ejemplo.test/mate'],
          ['k', 'web'],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cBeto, externo))[2], isTrue);

    // REQ #A trae el hilo completo; #e solo la respuesta directa;
    // #I el externo.
    var r = await pedir(lector, 'q-a', {
      'kinds': [1111],
      '#A': [coord]
    });
    print('hilo #A: ${r.eventos.map((e) => e['content']).toList()}');
    expect(r.eventos.map((e) => e['id']).toSet(), {primero.id, respuesta.id});
    r = await pedir(lector, 'q-e', {
      'kinds': [1111],
      '#e': [primero.id]
    });
    expect(r.eventos.map((e) => e['id']), [respuesta.id]);
    r = await pedir(lector, 'q-i', {
      'kinds': [1111],
      '#I': ['https://ejemplo.test/mate']
    });
    expect(r.eventos.map((e) => e['id']), [externo.id]);

    // Rechazos: no se guardan (OK false invalid ... NIP-22).
    List<List<String>> base() => [
          ['A', coord],
          ['K', '30023'],
          ['P', ana.publicKey],
          ['a', coord],
          ['k', '30023'],
          ['p', ana.publicKey],
        ];
    final rotos = <Event>[
      // Sin raíz (solo padre).
      Event.create(beto,
          kind: 1111,
          content: 'x',
          tags: [
            ['a', coord],
            ['k', '30023'],
            ['p', ana.publicKey],
          ],
          createdAt: ahora + 4),
      // Sin K.
      Event.create(beto,
          kind: 1111,
          content: 'x',
          tags: base()..removeWhere((t) => t[0] == 'K'),
          createdAt: ahora + 5),
      // Comentar una nota kind 1: prohibido, va por NIP-10.
      Event.create(beto,
          kind: 1111,
          content: 'x',
          tags: [
            ['E', articulo.id, '', ana.publicKey],
            ['K', '1'],
            ['P', ana.publicKey],
            ['e', articulo.id, '', ana.publicKey],
            ['k', '1'],
            ['p', ana.publicKey],
          ],
          createdAt: ahora + 6),
      // K no coincide con el kind de la coordenada.
      Event.create(beto,
          kind: 1111,
          content: 'x',
          tags: base()..[1] = ['K', '30024'],
          createdAt: ahora + 7),
      // P no es el autor de la coordenada.
      Event.create(beto,
          kind: 1111,
          content: 'x',
          tags: base()..[2] = ['P', carla.publicKey],
          createdAt: ahora + 8),
      // Padre distinto de la raíz y no es otro comentario.
      Event.create(beto,
          kind: 1111,
          content: 'x',
          tags: [
            ['A', coord],
            ['K', '30023'],
            ['P', ana.publicKey],
            ['e', articulo.id, '', ana.publicKey],
            ['k', '30023'],
            ['p', ana.publicKey],
          ],
          createdAt: ahora + 9),
      // Externo con K numérico en vez del tipo NIP-73.
      Event.create(beto,
          kind: 1111,
          content: 'x',
          tags: [
            ['I', 'https://ejemplo.test/mate'],
            ['K', '1063'],
            ['i', 'https://ejemplo.test/mate'],
            ['k', '1063'],
          ],
          createdAt: ahora + 10),
      // Sin contenido.
      Event.create(beto,
          kind: 1111, content: '', tags: base(), createdAt: ahora + 11),
    ];
    for (final roto in rotos) {
      final ok = await publicar(cBeto, roto);
      print('rechazado: $ok');
      expect(ok[2], isFalse);
      expect(ok[3], contains('NIP-22'));
    }
    r = await pedir(lector, 'q-todos', {
      'kinds': [1111]
    });
    expect(r.eventos, hasLength(3),
        reason: 'solo los 3 comentarios válidos quedaron guardados');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(22));
  });
}
