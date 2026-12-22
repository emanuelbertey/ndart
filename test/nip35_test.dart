// NIP-35 torrents test over WebSocket: Ana publishes a complete
// kind 2003 index (title, x info hash v1, file with path and
// size, udp/http tracker, t categories movie/HD/4k and
// i references tcat/newznab/imdb/tmdb/ttvdb/mal/anilist),
// arrives live by `#x` and is queried by `#t`/`#i`; Beto
// comments kind 2004 with e root to the torrent, Ana replies with
// root+reply and another positional comment without markers.
// Rejections without storing: without title/x/file, repeated title/x,
// x that is not SHA-1 hex40, file without size/broken size or with
// leading zeros/absolute path or with ../repeated path,
// broken or repeated tracker, t category with spaces or
// repeated, broken catalog i (prefix outside the spec,
// imdb without tt, tmdb broken type, tcat with empty, newznab 0) or
// repeated, comment without content/without e/broken e/broken
// marker/two root/two reply/reply without root/broken p. NIP-11
// declares 35 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-35: torrent 2003, comment 2004 and rejections', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();

    const infoHash = 'da39a3ee5e6b4b0d3255bfef95601890afd80709';
    cReader.send([
      'REQ',
      'torrents',
      {
        'kinds': [2003],
        '#x': [infoHash],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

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
    final torrent = Event.create(
      ana,
      kind: 2003,
      content: 'Descripción larga del torrent.',
      tags: tagsTorrent(),
      createdAt: now,
    );
    expect((await publish(cAna, torrent))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], torrent.id);
    cReader.send(['CLOSE', 'torrents']);
    print('complete torrent 2003 live by #x: OK');

    // Minimum: without tracker/category/catalog, empty content.
    final minimum = Event.create(
      beto,
      kind: 2003,
      content: '',
      tags: [
        ['title', 'Datos sueltos'],
        ['x', '0123456789abcdef0123456789abcdef01234567'],
        ['file', 'datos.zip', '0'],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cBeto, minimum))[2], isTrue);

    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [2003],
      '#t': ['HD'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {torrent.id});
    r = await reqUntilEose(cReader, 'q2', {
      '#i': ['imdb:tt15239678'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {torrent.id});
    print('#t category and #i catalog filters: OK');

    // 2004 comments: root to the torrent, root+reply, positional.
    final comment = Event.create(
      beto,
      kind: 2004,
      content: 'se baja rápido, gracias',
      tags: [
        ['e', torrent.id, 'wss://relay.example.com', 'root', ana.publicKey],
        ['p', ana.publicKey],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cBeto, comment))[2], isTrue);
    final response = Event.create(
      ana,
      kind: 2004,
      content: 'de nada',
      tags: [
        ['e', torrent.id, '', 'root'],
        ['e', comment.id, '', 'reply', beto.publicKey],
        ['p', beto.publicKey],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cAna, response))[2], isTrue);
    final positional = Event.create(
      beto,
      kind: 2004,
      content: 'otro comentario a la vieja usanza',
      tags: [
        ['e', torrent.id],
      ],
      createdAt: now + 4,
    );
    expect((await publish(cBeto, positional))[2], isTrue);
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [2004],
      '#e': [torrent.id],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      comment.id,
      response.id,
      positional.id,
    });
    print('2004 comments root/root+reply/positional by #e: OK');

    List<List<String>> withoutTag(String name) =>
        tagsTorrent().where((t) => t[0] != name).toList();
    List<List<String>> withTag(List<String> tag) => [...tagsTorrent(), tag];
    List<List<String>> replaces(String name, List<String> tag) => [
      ...withoutTag(name),
      tag,
    ];

    final invalid = <(String, int, String, List<List<String>>)>[
      ('without title', 2003, 'x', withoutTag('title')),
      ('title empty', 2003, 'x', replaces('title', ['title', '  '])),
      ('title repetido', 2003, 'x', withTag(['title', 'otro'])),
      ('without x', 2003, 'x', withoutTag('x')),
      ('x repetido', 2003, 'x', withTag(['x', infoHash])),
      ('x not SHA-1', 2003, 'x', replaces('x', ['x', 'abc123'])),
      (
        'x en mayúscula',
        2003,
        'x',
        replaces('x', ['x', infoHash.toUpperCase()]),
      ),
      ('without file', 2003, 'x', withoutTag('file')),
      ('file without size', 2003, 'x', replaces('file', ['file', 'a.mkv'])),
      (
        'file tamaño roto',
        2003,
        'x',
        replaces('file', ['file', 'a.mkv', 'mucho']),
      ),
      (
        'file tamaño con ceros',
        2003,
        'x',
        replaces('file', ['file', 'a.mkv', '007']),
      ),
      (
        'file path absoluto',
        2003,
        'x',
        replaces('file', ['file', '/etc/passwd', '10']),
      ),
      (
        'file path con ..',
        2003,
        'x',
        replaces('file', ['file', '../fuera.mkv', '10']),
      ),
      (
        'file repetido',
        2003,
        'x',
        withTag(['file', 'pelicula/pelicula.mkv', '1']),
      ),
      (
        'tracker broken',
        2003,
        'x',
        withTag(['tracker', 'tracker.example.com']),
      ),
      (
        'tracker repetido',
        2003,
        'x',
        withTag(['tracker', 'udp://tracker.example.com:1337/announce']),
      ),
      ('category with spaces', 2003, 'x', withTag(['t', 'ciencia ficción'])),
      ('repeated category', 2003, 'x', withTag(['t', 'movie'])),
      ('i prefix outside spec', 2003, 'x', withTag(['i', 'github:alguien'])),
      ('i imdb without tt', 2003, 'x', withTag(['i', 'imdb:15239678'])),
      ('i tmdb broken type', 2003, 'x', withTag(['i', 'tmdb:libro:123'])),
      ('i tcat with empty', 2003, 'x', withTag(['i', 'tcat:video,,4k'])),
      ('i newznab cero', 2003, 'x', withTag(['i', 'newznab:0'])),
      ('i repetido', 2003, 'x', withTag(['i', 'imdb:tt15239678'])),
      (
        'comentario sin contenido',
        2004,
        '  ',
        [
          ['e', torrent.id, '', 'root'],
        ],
      ),
      ('comentario without e', 2004, 'hola', []),
      (
        'comentario e roto',
        2004,
        'hola',
        [
          ['e', 'no-es-hex'],
        ],
      ),
      (
        'comentario marcador roto',
        2004,
        'hola',
        [
          ['e', torrent.id, '', 'padre'],
        ],
      ),
      (
        'comentario dos root',
        2004,
        'hola',
        [
          ['e', torrent.id, '', 'root'],
          ['e', minimum.id, '', 'root'],
        ],
      ),
      (
        'comentario reply sin root',
        2004,
        'hola',
        [
          ['e', comment.id, '', 'reply'],
        ],
      ),
      (
        'comentario dos reply',
        2004,
        'hola',
        [
          ['e', torrent.id, '', 'root'],
          ['e', comment.id, '', 'reply'],
          ['e', positional.id, '', 'reply'],
        ],
      ),
      (
        'comentario p roto',
        2004,
        'hola',
        [
          ['e', torrent.id, '', 'root'],
          ['p', 'no-es-hex'],
        ],
      ),
    ];
    for (var n = 0; n < invalid.length; n++) {
      final (name, kind, content, tags) = invalid[n];
      final ev = Event.create(
        ana,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: now + 100 + n,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-35'), reason: name);
      print('  rejection $name: ${ok[3]}');
    }

    // Nothing rejected was stored.
    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [2003, 2004],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      torrent.id,
      minimum.id,
      comment.id,
      response.id,
      positional.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(35));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
