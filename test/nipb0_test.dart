// NIP-B0 test over WebSocket: spec web bookmark 39701
// (d without https, title/published_at/t) live,
// edit with same d replaces keeping
// published_at, http bookmark with full scheme,
// minimal with empty content, another author with the same d
// coexists, comment 1111 root A/K=39701, #d/#t
// filters. Rejections without storing or clobbering the valid:
// d with https://, d with //, uppercase host, d with
// credentials, d without host, invalid port, without d,
// two d, repeated/empty title, non-numeric / future
// published_at, repeated t. NIP-11 declares B0 in
// extensions (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-B0: web bookmarks 39701', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final reader = await rt.connect();
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [39701, 1111],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');

    Future<Event> liveReceived(Event ev, dynamic conn) async {
      expect((await publish(conn, ev))[2], isTrue);
      final m = await reader.next();
      expect(m[0], 'EVENT');
      expect(m[2]['id'], ev.id);
      return ev;
    }

    // Spec example: implicit https in the d.
    final marker = await liveReceived(
      Event.create(
        ana,
        kind: 39701,
        content:
            'A marvelous insight by Alice about the '
            'nature of blogs and posts.',
        tags: [
          ['d', 'alice.blog/post'],
          ['published_at', '${now - 3600}'],
          ['title', 'Blog insights by Alice'],
          ['t', 'post'],
          ['t', 'insight'],
        ],
        createdAt: now,
      ),
      cAna,
    );

    // Another scheme keeps the full URI.
    final http = await liveReceived(
      Event.create(
        ana,
        kind: 39701,
        content: '',
        tags: [
          ['d', 'http://example.com:8080/viejo?x=1#seccion'],
          ['t', 'archivo'],
        ],
        createdAt: now + 1,
      ),
      cAna,
    );

    // Minimal: only d, empty content (the spec allows it).
    final minimum = await liveReceived(
      Event.create(
        beto,
        kind: 39701,
        content: '',
        tags: [
          ['d', 'example.org'],
        ],
        createdAt: now + 2,
      ),
      cBeto,
    );

    // Same d, another author: addressable by author, coexists.
    final fromBeto = await liveReceived(
      Event.create(
        beto,
        kind: 39701,
        content: 'También lo guardé',
        tags: [
          ['d', 'alice.blog/post'],
          ['t', 'post'],
        ],
        createdAt: now + 3,
      ),
      cBeto,
    );

    // Reply: NIP-22 comment root A/K=39701.
    final coordinate = '39701:${ana.publicKey}:alice.blog/post';
    final comment = await liveReceived(
      Event.create(
        beto,
        kind: 1111,
        content: 'Buenísimo',
        tags: [
          ['A', coordinate],
          ['K', '39701'],
          ['P', ana.publicKey],
          ['a', coordinate],
          ['k', '39701'],
          ['p', ana.publicKey],
        ],
        createdAt: now + 4,
      ),
      cBeto,
    );
    reader.send(['CLOSE', 'vivo']);

    // Editing (same d, newer) replaces; published_at
    // stays the first publication one.
    final edited = Event.create(
      ana,
      kind: 39701,
      content: 'Descripción corregida',
      tags: [
        ['d', 'alice.blog/post'],
        ['published_at', '${now - 3600}'],
        ['title', 'Blog insights by Alice'],
        ['t', 'post'],
      ],
      createdAt: now + 5,
    );
    expect((await publish(cAna, edited))[2], isTrue);

    var r = await reqUntilEose(reader, 'por-d', {
      'kinds': [39701],
      '#d': ['alice.blog/post'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {edited.id, fromBeto.id});
    r = await reqUntilEose(reader, 'por-t', {
      'kinds': [39701],
      '#t': ['archivo'],
    });
    expect(r.events.map((e) => e['id']), [http.id]);
    r = await reqUntilEose(reader, 'hilo', {
      'kinds': [1111],
      '#A': [coordinate],
    });
    expect(r.events.map((e) => e['id']), [comment.id]);

    final invalid = <(String, Event)>[];
    var t = now + 10;
    void bad(
      String name,
      List<List<String>> tags, {
      String content = 'x',
      int? created,
    }) {
      invalid.add((
        name,
        Event.create(
          ana,
          kind: 39701,
          content: content,
          tags: tags,
          createdAt: created ?? t++,
        ),
      ));
    }

    bad('d with https://', [
      ['d', 'https://alice.blog/post'],
    ]);
    bad('d with //', [
      ['d', '//alice.blog/post'],
    ]);
    bad('uppercase host', [
      ['d', 'Alice.Blog/post'],
    ]);
    bad('d with credentials', [
      ['d', 'http://ana:secreto@example.com/'],
    ]);
    bad('d without host', [
      ['d', '/solo/ruta'],
    ]);
    bad('d loose word with leading hyphen', [
      ['d', '-no-es-host.example/post'],
    ]);
    bad('invalid port', [
      ['d', 'example.com:99999/post'],
    ]);
    bad('without d', [
      ['title', 'Sin URI'],
    ]);
    bad('dos d', [
      ['d', 'example.com/a'],
      ['d', 'example.com/b'],
    ]);
    bad('title repetido', [
      ['d', 'example.com/a'],
      ['title', 'Uno'],
      ['title', 'Dos'],
    ]);
    bad('title empty', [
      ['d', 'example.com/a'],
      ['title', '  '],
    ]);
    bad('published_at not numeric', [
      ['d', 'example.com/a'],
      ['published_at', 'ayer'],
    ]);
    bad('published_at futuro', [
      ['d', 'example.com/a'],
      ['published_at', '${now + 7200}'],
    ]);
    bad('t repetido', [
      ['d', 'example.com/a'],
      ['t', 'post'],
      ['t', 'post'],
    ]);

    for (final (name, ev) in invalid) {
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-B0'), reason: name);
      print('  rejection $name: ${ok[3]}');
    }

    // Only the current valid ones remained (the original
    // bookmark was replaced by the edit).
    r = await reqUntilEose(reader, 'todos', {
      'kinds': [39701],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      edited.id,
      http.id,
      minimum.id,
      fromBeto.id,
    });
    expect(r.events.map((e) => e['id']), isNot(contains(marker.id)));

    final info = await rt.info11();
    print(
      'supported_nip_extensions: '
      '${info['supported_nip_extensions']}',
    );
    expect(info['supported_nip_extensions'], contains('B0'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
