// NIP-84 highlights test over WebSocket: Ana highlights a
// fragment of a Beto kind 30023 article (`a`+`e` tags,
// author/editor `p` with the spec example shape and
// `context`, arrives live), Carla highlights an external URL
// with `r` + `comment` (quote highlight: `r` source, `r` and
// comment `p` mention), Beto highlights a book by
// NIP-73 `i` and a NIP-94 audio with empty content and `e`
// source; a text highlight without source gets in (source is
// SHOULD). Queried by `#a`/`#e`/`#r`/`#i`/`#p`.
// Rejections without storing: without content or source, comment without
// source, duplicate or empty context/comment, broken or repeated
// e/a/i/r/p, unknown p role or in 3rd element,
// unknown r mark, two r source, and in quote highlight
// p without role / r without mark; mention without comment does not go either.
// NIP-11 declares 84 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test(
    'NIP-84: highlight, quote highlight, external, media, filters',
    () async {
      final rt = await start();
      addTearDown(rt.close);
      final ana = NostrKeys.generate();
      final beto = NostrKeys.generate();
      final carla = NostrKeys.generate();
      final editor = NostrKeys.generate();
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final cAna = await rt.connect();
      final cBeto = await rt.connect();
      final cCarla = await rt.connect();
      final cReader = await rt.connect();

      cReader.send([
        'REQ',
        'destacados',
        {
          'kinds': [9802],
        },
      ]);
      expect((await cReader.next())[0], 'EOSE');

      // Beto article that Ana will highlight.
      final article = Event.create(
        beto,
        kind: 30023,
        content:
            '# Relay\n\nUn relay guarda eventos firmados y los '
            'sirve a quien los pide por filtro.',
        tags: [
          ['d', 'relay'],
          ['title', 'Relay'],
        ],
        createdAt: now,
      );
      expect((await publish(cBeto, article))[2], isTrue);

      final featured = Event.create(
        ana,
        kind: 9802,
        content: 'guarda eventos firmados',
        tags: [
          ['a', '30023:${beto.publicKey}:relay', 'wss://relay.example.com'],
          ['e', article.id, 'wss://relay.example.com', beto.publicKey],
          ['p', beto.publicKey, 'wss://relay.example.com', 'author'],
          ['p', editor.publicKey, 'wss://relay.example.com', 'editor'],
          [
            'context',
            'Un relay guarda eventos firmados y los sirve a quien '
                'los pide por filtro.',
          ],
        ],
        createdAt: now + 10,
      );
      expect((await publish(cAna, featured))[2], isTrue);
      final live = await cReader.next();
      expect(live[0], 'EVENT');
      expect(live[2]['id'], featured.id);
      print('live highlight 9802: ${live[2]['content']}');
      cReader.send(['CLOSE', 'destacados']);

      // Quote highlight: Carla quotes a URL, comments and mentions
      // Ana and another URL; source and mentions are marked.
      final quote = Event.create(
        carla,
        kind: 9802,
        content: 'la firma es la identidad',
        tags: [
          ['r', 'https://example.com/firmas', 'source'],
          ['r', 'https://example.com/otra', 'mention'],
          ['p', beto.publicKey, '', 'author'],
          ['p', ana.publicKey, '', 'mention'],
          ['comment', 'Esto que dice Beto, mirá Ana, es la clave.'],
        ],
        createdAt: now + 20,
      );
      expect((await publish(cCarla, quote))[2], isTrue);

      // NIP-73 external: a book by ISBN, author without role (without
      // comment no need to distinguish) and free-text r.
      final book = Event.create(
        beto,
        kind: 9802,
        content:
            'El Aleph es uno de los puntos del espacio que '
            'contiene todos los puntos.',
        tags: [
          ['i', 'isbn:9789500766697'],
          ['r', 'El Aleph, Jorge Luis Borges (1949)'],
          ['p', ana.publicKey],
        ],
        createdAt: now + 30,
      );
      expect((await publish(cBeto, book))[2], isTrue);

      // Media without text: empty content, the e source identifies
      // the highlighted NIP-94 audio.
      final audio = Event.create(
        beto,
        kind: 1063,
        content: '',
        tags: [
          ['url', 'https://example.com/charla.mp3'],
          ['m', 'audio/mpeg'],
          ['x', 'a' * 64],
          ['ox', 'a' * 64],
        ],
        createdAt: now + 40,
      );
      expect((await publish(cBeto, audio))[2], isTrue);
      final featuredAudio = Event.create(
        ana,
        kind: 9802,
        content: '',
        tags: [
          ['e', audio.id],
          ['comment', 'El minuto 12 es imperdible.'],
        ],
        createdAt: now + 41,
      );
      expect((await publish(cAna, featuredAudio))[2], isTrue);

      // Bare text without source: the spec asks it with SHOULD,
      // not MUST, so it gets in.
      final bare = Event.create(
        carla,
        kind: 9802,
        content: 'frase suelta que me gustó',
        tags: [],
        createdAt: now + 50,
      );
      expect((await publish(cCarla, bare))[2], isTrue);

      var r = await reqUntilEose(cReader, 'q1', {
        'kinds': [9802],
        '#a': ['30023:${beto.publicKey}:relay'],
      });
      expect(r.events.map((e) => e['id']).toSet(), {featured.id});
      r = await reqUntilEose(cReader, 'q2', {
        'kinds': [9802],
        '#e': [article.id],
      });
      expect(r.events.map((e) => e['id']).toSet(), {featured.id});
      r = await reqUntilEose(cReader, 'q3', {
        'kinds': [9802],
        '#r': ['https://example.com/firmas'],
      });
      expect(r.events.map((e) => e['id']).toSet(), {quote.id});
      r = await reqUntilEose(cReader, 'q4', {
        'kinds': [9802],
        '#i': ['isbn:9789500766697'],
      });
      expect(r.events.map((e) => e['id']).toSet(), {book.id});
      r = await reqUntilEose(cReader, 'q5', {
        'kinds': [9802],
        '#p': [editor.publicKey],
      });
      expect(r.events.map((e) => e['id']).toSet(), {featured.id});
      print('#a/#e/#r/#i/#p filters, quote, external and media: OK');

      // Rejections: invalid shape is not stored.
      List<List<String>> base() => [
        ['r', 'https://example.com/fuente'],
      ];
      List<List<String>> withTag(List<String> tag) => [...base(), tag];

      final invalid = <(String, String, List<List<String>>)>[
        ('without content nor source', '', []),
        (
          'comment sin fuente',
          'frase',
          [
            ['comment', 'miren esto'],
          ],
        ),
        (
          'context duplicado',
          'frase',
          [
            ['r', 'https://example.com/fuente'],
            ['context', 'uno'],
            ['context', 'dos'],
          ],
        ),
        (
          'context vacío',
          'frase',
          [
            ['r', 'https://example.com/fuente'],
            ['context', '  '],
          ],
        ),
        (
          'comment duplicado',
          'frase',
          [
            ['r', 'https://example.com/fuente', 'source'],
            ['comment', 'uno'],
            ['comment', 'dos'],
          ],
        ),
        (
          'comment vacío',
          'frase',
          [
            ['r', 'https://example.com/fuente', 'source'],
            ['comment', ''],
          ],
        ),
        ('e broken', 'frase', withTag(['e', 'xyz'])),
        (
          'e hint broken',
          'frase',
          withTag(['e', 'b' * 64, 'https://x.example']),
        ),
        (
          'e repetido',
          'frase',
          [
            ['e', 'b' * 64],
            ['e', 'b' * 64],
          ],
        ),
        ('a broken', 'frase', withTag(['a', '30023:no-es-pubkey:relay'])),
        (
          'a kind gigante',
          'frase',
          withTag(['a', '99999:${beto.publicKey}:x']),
        ),
        ('i without type', 'frase', withTag(['i', '9789500766697'])),
        ('i with spaces', 'frase', withTag(['i', 'isbn:978 950'])),
        (
          'r vacío',
          'frase',
          [
            ['r', '  '],
          ],
        ),
        (
          'r marca rota',
          'frase',
          [
            ['r', 'https://example.com/fuente', 'original'],
          ],
        ),
        (
          'dos r source',
          'frase',
          [
            ['r', 'https://example.com/una', 'source'],
            ['r', 'https://example.com/otra', 'source'],
            ['comment', 'cita'],
          ],
        ),
        (
          'r repetido',
          'frase',
          [
            ['r', 'https://example.com/fuente'],
            ['r', 'https://example.com/fuente'],
          ],
        ),
        ('p broken', 'frase', withTag(['p', 'xyz'])),
        (
          'p hint broken',
          'frase',
          withTag(['p', beto.publicKey, 'https://x.example']),
        ),
        (
          'p broken role',
          'frase',
          withTag(['p', beto.publicKey, '', 'traductor']),
        ),
        (
          'p rol en 3.er elemento',
          'frase',
          withTag(['p', beto.publicKey, 'author']),
        ),
        (
          'p repetido',
          'frase',
          [
            ...withTag(['p', beto.publicKey, '', 'author']),
            ['p', beto.publicKey, '', 'author'],
          ],
        ),
        (
          'quote p sin rol',
          'frase',
          [
            ['r', 'https://example.com/fuente', 'source'],
            ['p', beto.publicKey],
            ['comment', 'cita'],
          ],
        ),
        (
          'quote r sin marca',
          'frase',
          [
            ['r', 'https://example.com/fuente'],
            ['comment', 'cita'],
          ],
        ),
        (
          'p mention sin comment',
          'frase',
          withTag(['p', ana.publicKey, '', 'mention']),
        ),
        (
          'r mention sin comment',
          'frase',
          [
            ['r', 'https://example.com/fuente'],
            ['r', 'https://example.com/otra', 'mention'],
          ],
        ),
      ];
      for (var i = 0; i < invalid.length; i++) {
        final (name, content, tags) = invalid[i];
        final ev = Event.create(
          ana,
          kind: 9802,
          content: content,
          tags: tags,
          createdAt: now + 100 + i,
        );
        final ok = await publish(cAna, ev);
        expect(ok[2], isFalse, reason: name);
        expect(ok[3], contains('NIP-84'), reason: name);
        print('rejection $name: ${ok[3]}');
      }

      r = await reqUntilEose(cReader, 'q6', {
        'kinds': [9802],
      });
      expect(r.events.map((e) => e['id']).toSet(), {
        featured.id,
        quote.id,
        book.id,
        featuredAudio.id,
        bare.id,
      });

      final info = await rt.info11();
      print('supported_nips: ${info['supported_nips']}');
      expect(info['supported_nips'], contains(84));
      expect(info['supported_nips'], contains(65));
      expect(info['supported_nips'], contains(66));
    },
  );
}
