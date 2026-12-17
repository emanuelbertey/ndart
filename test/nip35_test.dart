/// Test NIP-35 torrents por WebSocket: Ana publica un índice
/// kind 2003 completo (title, x info hash v1, file con path y
/// tamaño, tracker udp/http, categorías t movie/HD/4k y
/// referencias i tcat/newznab/imdb/tmdb/ttvdb/mal/anilist),
/// llega en vivo por `#x` y se consulta por `#t`/`#i`; Beto
/// comenta kind 2004 con e root al torrent, Ana responde con
/// root+reply y otro comentario posicional sin marcadores.
/// Rechazos sin guardar: sin title/x/file, title/x repetidos,
/// x que no es SHA-1 hex40, file sin tamaño/tamaño roto o con
/// ceros a la izquierda/path absoluto o con ../path repetido,
/// tracker roto o repetido, categoría t con espacios o
/// repetida, i de catálogo roto (prefijo fuera de la spec,
/// imdb sin tt, tmdb tipo roto, tcat con vacío, newznab 0) o
/// repetido, comentario sin contenido/sin e/e roto/marcador
/// roto/dos root/dos reply/reply sin root/p roto. NIP-11
/// declara 35 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-35: torrent 2003, comentario 2004 y rechazos', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    const infoHash = 'da39a3ee5e6b4b0d3255bfef95601890afd80709';
    cLector.enviar([
      'REQ',
      'torrents',
      {
        'kinds': [2003],
        '#x': [infoHash]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    List<List<String>> tagsTorrent() => [
          ['title', 'Película de ejemplo (2026)'],
          ['x', infoHash],
          ['file', 'pelicula/pelicula.mkv', '734003200'],
          ['file', 'pelicula/subs/es.srt', '48213'],
          ['tracker', 'udp://tracker.example.com:1337/announce'],
          ['tracker', 'http://tracker.example.net/announce'],
          ['i', 'tcat:video,movie,4k'],
          ['i', 'newznab:2045'],
          ['i', 'imdb:tt15239678'],
          ['i', 'tmdb:movie:693134'],
          ['i', 'ttvdb:movie:290272'],
          ['i', 'mal:anime:9253'],
          ['i', 'anilist:manga:17517'],
          ['t', 'movie'],
          ['t', 'HD'],
          ['t', '4k'],
        ];
    final torrent = Event.create(ana,
        kind: 2003,
        content: 'Descripción larga del torrent.',
        tags: tagsTorrent(),
        createdAt: ahora);
    expect((await publicar(cAna, torrent))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], torrent.id);
    cLector.enviar(['CLOSE', 'torrents']);
    print('torrent 2003 completo en vivo por #x: OK');

    // Mínimo: sin tracker/categoría/catálogo, content vacío.
    final minimo = Event.create(beto,
        kind: 2003,
        content: '',
        tags: [
          ['title', 'Datos sueltos'],
          ['x', '0123456789abcdef0123456789abcdef01234567'],
          ['file', 'datos.zip', '0'],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, minimo))[2], isTrue);

    var r = await pedir(cLector, 'q1', {
      'kinds': [2003],
      '#t': ['HD']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {torrent.id});
    r = await pedir(cLector, 'q2', {
      '#i': ['imdb:tt15239678']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {torrent.id});
    print('filtros #t categoría y #i catálogo: OK');

    // Comentarios 2004: root al torrent, root+reply, posicional.
    final comentario = Event.create(beto,
        kind: 2004,
        content: 'se baja rápido, gracias',
        tags: [
          ['e', torrent.id, 'wss://relay.example.com', 'root', ana.publicKey],
          ['p', ana.publicKey],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cBeto, comentario))[2], isTrue);
    final respuesta = Event.create(ana,
        kind: 2004,
        content: 'de nada',
        tags: [
          ['e', torrent.id, '', 'root'],
          ['e', comentario.id, '', 'reply', beto.publicKey],
          ['p', beto.publicKey],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cAna, respuesta))[2], isTrue);
    final posicional = Event.create(beto,
        kind: 2004,
        content: 'otro comentario a la vieja usanza',
        tags: [
          ['e', torrent.id],
        ],
        createdAt: ahora + 4);
    expect((await publicar(cBeto, posicional))[2], isTrue);
    r = await pedir(cLector, 'q3', {
      'kinds': [2004],
      '#e': [torrent.id]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {comentario.id, respuesta.id, posicional.id});
    print('comentarios 2004 root/root+reply/posicional por #e: OK');

    List<List<String>> sin(String nombre) =>
        tagsTorrent().where((t) => t[0] != nombre).toList();
    List<List<String>> con(List<String> tag) => [...tagsTorrent(), tag];
    List<List<String>> reemplaza(String nombre, List<String> tag) =>
        [...sin(nombre), tag];

    final invalidos = <(String, int, String, List<List<String>>)>[
      ('sin title', 2003, 'x', sin('title')),
      ('title vacío', 2003, 'x', reemplaza('title', ['title', '  '])),
      ('title repetido', 2003, 'x', con(['title', 'otro'])),
      ('sin x', 2003, 'x', sin('x')),
      ('x repetido', 2003, 'x', con(['x', infoHash])),
      ('x no SHA-1', 2003, 'x', reemplaza('x', ['x', 'abc123'])),
      (
        'x en mayúscula',
        2003,
        'x',
        reemplaza('x', ['x', infoHash.toUpperCase()])
      ),
      ('sin file', 2003, 'x', sin('file')),
      ('file sin tamaño', 2003, 'x', reemplaza('file', ['file', 'a.mkv'])),
      (
        'file tamaño roto',
        2003,
        'x',
        reemplaza('file', ['file', 'a.mkv', 'mucho'])
      ),
      (
        'file tamaño con ceros',
        2003,
        'x',
        reemplaza('file', ['file', 'a.mkv', '007'])
      ),
      (
        'file path absoluto',
        2003,
        'x',
        reemplaza('file', ['file', '/etc/passwd', '10'])
      ),
      (
        'file path con ..',
        2003,
        'x',
        reemplaza('file', ['file', '../fuera.mkv', '10'])
      ),
      ('file repetido', 2003, 'x', con(['file', 'pelicula/pelicula.mkv', '1'])),
      ('tracker roto', 2003, 'x', con(['tracker', 'tracker.example.com'])),
      (
        'tracker repetido',
        2003,
        'x',
        con(['tracker', 'udp://tracker.example.com:1337/announce'])
      ),
      ('categoría con espacios', 2003, 'x', con(['t', 'ciencia ficción'])),
      ('categoría repetida', 2003, 'x', con(['t', 'movie'])),
      ('i prefijo fuera de spec', 2003, 'x', con(['i', 'github:alguien'])),
      ('i imdb sin tt', 2003, 'x', con(['i', 'imdb:15239678'])),
      ('i tmdb tipo roto', 2003, 'x', con(['i', 'tmdb:libro:123'])),
      ('i tcat con vacío', 2003, 'x', con(['i', 'tcat:video,,4k'])),
      ('i newznab cero', 2003, 'x', con(['i', 'newznab:0'])),
      ('i repetido', 2003, 'x', con(['i', 'imdb:tt15239678'])),
      (
        'comentario sin contenido',
        2004,
        '  ',
        [
          ['e', torrent.id, '', 'root']
        ]
      ),
      ('comentario sin e', 2004, 'hola', []),
      (
        'comentario e roto',
        2004,
        'hola',
        [
          ['e', 'no-es-hex']
        ]
      ),
      (
        'comentario marcador roto',
        2004,
        'hola',
        [
          ['e', torrent.id, '', 'padre']
        ]
      ),
      (
        'comentario dos root',
        2004,
        'hola',
        [
          ['e', torrent.id, '', 'root'],
          ['e', minimo.id, '', 'root'],
        ]
      ),
      (
        'comentario reply sin root',
        2004,
        'hola',
        [
          ['e', comentario.id, '', 'reply']
        ]
      ),
      (
        'comentario dos reply',
        2004,
        'hola',
        [
          ['e', torrent.id, '', 'root'],
          ['e', comentario.id, '', 'reply'],
          ['e', posicional.id, '', 'reply'],
        ]
      ),
      (
        'comentario p roto',
        2004,
        'hola',
        [
          ['e', torrent.id, '', 'root'],
          ['p', 'no-es-hex'],
        ]
      ),
    ];
    for (var n = 0; n < invalidos.length; n++) {
      final (nombre, kind, contenido, tags) = invalidos[n];
      final ev = Event.create(ana,
          kind: kind,
          content: contenido,
          tags: tags,
          createdAt: ahora + 100 + n);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-35'), reason: nombre);
      print('  rechazo $nombre: ${ok[3]}');
    }

    // Nada de lo rechazado quedó guardado.
    r = await pedir(cLector, 'q4', {
      'kinds': [2003, 2004]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {torrent.id, minimo.id, comentario.id, respuesta.id, posicional.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(35));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
