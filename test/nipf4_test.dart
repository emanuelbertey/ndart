// NIP-F4 test over WebSocket: the podcast (its own key
// pair) publishes metadata 10154 with p host/editor authors
// and websites, edits it and replaces (the old one does not clobber);
// episode 54 with two audios (with and without media type) live
// and by REQ; the author declares authored 10064 and a
// listener favorites 10054 with p+url, queryable by `#p`.
// Rejections without storing or clobbering the valid: 10154 without
// title/image/description, duplicates, non-http(s)
// image/website, repeated website/author, role outside
// host/cohost/editor, non-hex64 p and non-empty content; 54
// without title/audio, non-http(s)/repeated audio and media type
// that is not audio/*; 10064 with url or repeated/non-hex64 p;
// 10054 with broken url or repeated item. NIP-11 declares F4
// in extensions (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-F4: podcast 10154, episode 54, lists 10064/10054', () async {
    final rt = await start();
    addTearDown(rt.close);
    final podcast = NostrKeys.generate();
    final author = NostrKeys.generate();
    final editor = NostrKeys.generate();
    final listener = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cPodcast = await rt.connect();
    final cAuthor = await rt.connect();
    final cListener = await rt.connect();
    final cReader = await rt.connect();

    cReader.send([
      'REQ',
      'vivo',
      {
        'kinds': [54, 10154],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    List<List<String>> tagsMeta(String title) => [
      ['title', title],
      ['image', 'https://example.com/portada.jpg'],
      ['description', 'Charlas de relay y mate.'],
      ['website', 'https://example.com'],
      ['website', 'https://example.org/podcast'],
      ['p', author.publicKey, 'host'],
      ['p', editor.publicKey, 'editor'],
    ];
    final meta = Event.create(
      podcast,
      kind: 10154,
      content: '',
      tags: tagsMeta('Relay y Mate'),
      createdAt: now,
    );
    expect((await publish(cPodcast, meta))[2], isTrue);
    var m = await cReader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], meta.id);

    // Edit: same author+kind replaces; the old one does not clobber.
    final meta2 = Event.create(
      podcast,
      kind: 10154,
      content: '',
      tags: tagsMeta('Relay y Mate II'),
      createdAt: now + 10,
    );
    expect((await publish(cPodcast, meta2))[2], isTrue);
    expect((await cReader.next())[2]['id'], meta2.id);
    final metaOld = Event.create(
      podcast,
      kind: 10154,
      content: '',
      tags: tagsMeta('Viejo'),
      createdAt: now + 5,
    );
    // The old one neither clobbers nor is broadcast (replaceable NIP-01).
    expect((await publish(cPodcast, metaOld))[2], isTrue);

    final episode = Event.create(
      podcast,
      kind: 54,
      content: '# Episodio 1\nNotas del episodio.',
      tags: [
        ['title', 'Episodio 1: el relay'],
        ['image', 'https://example.com/ep1.jpg'],
        ['description', 'Primer episodio.'],
        ['audio', 'https://example.com/ep1.mp3', 'audio/mpeg'],
        ['audio', 'https://example.com/ep1.ogg', 'audio/ogg; codecs=opus'],
        ['t', 'nostr'],
      ],
      createdAt: now + 20,
    );
    expect((await publish(cPodcast, episode))[2], isTrue);
    m = await cReader.next();
    expect(m[2]['id'], episode.id);
    cReader.send(['CLOSE', 'vivo']);

    // The author declares herself author (crossing the client does)
    // and the listener marks it favorite with p + url.
    final authored = Event.create(
      author,
      kind: 10064,
      content: '',
      tags: [
        ['p', podcast.publicKey],
      ],
      createdAt: now + 30,
    );
    expect((await publish(cAuthor, authored))[2], isTrue);
    final favorites = Event.create(
      listener,
      kind: 10054,
      content: '',
      tags: [
        ['p', podcast.publicKey],
        ['url', 'https://example.com/feed.xml'],
      ],
      createdAt: now + 31,
    );
    expect((await publish(cListener, favorites))[2], isTrue);

    var request = await reqUntilEose(cReader, 'meta', {
      'kinds': [10154],
      'authors': [podcast.publicKey],
    });
    expect(request.events.map((e) => e['id']), [meta2.id]);
    request = await reqUntilEose(cReader, 'eps', {
      'kinds': [54],
      'authors': [podcast.publicKey],
    });
    expect(request.events.map((e) => e['id']), [episode.id]);
    request = await reqUntilEose(cReader, 'listas', {
      'kinds': [10054, 10064],
      '#p': [podcast.publicKey],
    });
    expect(request.events.map((e) => e['id']).toSet(), {
      authored.id,
      favorites.id,
    });
    print('F4: metadata replaces, episode and lists by #p OK');

    // Rejections: neither stored nor clobbering the valid metadata.
    final invalid = <(String, NostrKeys, int, String, List<List<String>>)>[
      (
        '10154 sin title',
        podcast,
        10154,
        '',
        [
          ['image', 'https://example.com/p.jpg'],
          ['description', 'x'],
        ],
      ),
      (
        '10154 title duplicado',
        podcast,
        10154,
        '',
        [
          ...tagsMeta('A'),
          ['title', 'B'],
        ],
      ),
      (
        '10154 image no http',
        podcast,
        10154,
        '',
        [
          ['title', 'A'],
          ['image', 'ftp://example.com/p.jpg'],
          ['description', 'x'],
        ],
      ),
      (
        '10154 website repetido',
        podcast,
        10154,
        '',
        [
          ...tagsMeta('A'),
          ['website', 'https://example.com'],
        ],
      ),
      (
        '10154 rol inválido',
        podcast,
        10154,
        '',
        [
          ['title', 'A'],
          ['image', 'https://example.com/p.jpg'],
          ['description', 'x'],
          ['p', author.publicKey, 'productor'],
        ],
      ),
      (
        '10154 autor repetido',
        podcast,
        10154,
        '',
        [
          ...tagsMeta('A'),
          ['p', author.publicKey, 'cohost'],
        ],
      ),
      (
        '10154 p no hex64',
        podcast,
        10154,
        '',
        [
          ['title', 'A'],
          ['image', 'https://example.com/p.jpg'],
          ['description', 'x'],
          ['p', 'abc', 'host'],
        ],
      ),
      ('10154 content not empty', podcast, 10154, 'hola', tagsMeta('A')),
      (
        '54 sin title',
        podcast,
        54,
        'notas',
        [
          ['audio', 'https://example.com/ep.mp3'],
        ],
      ),
      (
        '54 sin audio',
        podcast,
        54,
        'notas',
        [
          ['title', 'Episodio'],
        ],
      ),
      (
        '54 audio no http',
        podcast,
        54,
        'notas',
        [
          ['title', 'Episodio'],
          ['audio', 'ftp://example.com/ep.mp3'],
        ],
      ),
      (
        '54 audio repetido',
        podcast,
        54,
        'notas',
        [
          ['title', 'Episodio'],
          ['audio', 'https://example.com/ep.mp3', 'audio/mpeg'],
          ['audio', 'https://example.com/ep.mp3'],
        ],
      ),
      (
        '54 media type no audio',
        podcast,
        54,
        'notas',
        [
          ['title', 'Episodio'],
          ['audio', 'https://example.com/ep.mp3', 'video/mp4'],
        ],
      ),
      (
        '10064 con url',
        author,
        10064,
        '',
        [
          ['url', 'https://example.com'],
        ],
      ),
      (
        '10064 p repetido',
        author,
        10064,
        '',
        [
          ['p', podcast.publicKey],
          ['p', podcast.publicKey],
        ],
      ),
      (
        '10064 p no hex64',
        author,
        10064,
        '',
        [
          ['p', 'xyz'],
        ],
      ),
      (
        '10054 url rota',
        listener,
        10054,
        '',
        [
          ['url', 'example.com/feed'],
        ],
      ),
      (
        '10054 ítem repetido',
        listener,
        10054,
        '',
        [
          ['p', podcast.publicKey],
          ['p', podcast.publicKey],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, keys, kind, content, tags) = invalid[i];
      final ev = Event.create(
        keys,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: now + 100 + i,
      );
      final ok = await publish(cPodcast, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-F4'), reason: name);
    }
    print('F4: ${invalid.length} rejections without storing');

    request = await reqUntilEose(cReader, 'meta2', {
      'kinds': [10154],
      'authors': [podcast.publicKey],
    });
    expect(request.events.map((e) => e['id']), [meta2.id]);
    request = await reqUntilEose(cReader, 'eps2', {
      'kinds': [54],
    });
    expect(request.events.map((e) => e['id']), [episode.id]);

    final info = await rt.info11();
    print(
      'supported_nip_extensions: '
      '${info['supported_nip_extensions']}',
    );
    expect(info['supported_nip_extensions'], contains('F4'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
