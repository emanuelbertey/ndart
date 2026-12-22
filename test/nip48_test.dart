// NIP-48 test over WebSocket: bridged events with `proxy`
// tag in any kind (spec activitypub example,
// atproto, rss with guid, web, custom protocol and a
// 30023 article), live and by REQ; note without proxy gets in
// anyway (it is a regular Nostr event). Rejections without storing:
// duplicate proxy, shape other than 3 elements,
// protocol not lowercase token, and id not meeting its
// protocol format. NIP-11 declares 48 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-48: bridged events proxy', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();

    cReader.send([
      'REQ',
      'vivo',
      {
        'kinds': [1, 30023],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // Spec example: bridged ActivityPub object.
    final ap = Event.create(
      ana,
      kind: 1,
      content: "I'm vegan btw",
      tags: [
        [
          'proxy',
          'https://gleasonator.com/objects/'
              '8f6fac53-4f66-4c6e-ac7d-92e5e78c3e79',
          'activitypub',
        ],
      ],
      createdAt: now,
    );
    expect((await publish(cAna, ap))[2], isTrue);
    var m = await cReader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], ap.id);
    expect(m[2]['tags'], contains(equals(ap.tags.single)));

    // The other table protocols, with the spec
    // examples, plus a custom one (the list can be extended).
    final others = <(String, List<String>)>[
      (
        'atproto',
        [
          'proxy',
          'at://did:plc:zhbjlbmir5dganqhueg7y4i3/'
              'app.bsky.feed.post/3jt5hlibeol2i',
          'atproto',
        ],
      ),
      (
        'rss',
        [
          'proxy',
          'https://soapbox.pub/rss/feed.xml#'
              'https%3A%2F%2Fsoapbox.pub%2Fblog%2F'
              'mostr-fediverse-nostr-bridge',
          'rss',
        ],
      ),
      ('web', ['proxy', 'https://twitter.com/jack/status/20', 'web']),
      ('custom', ['proxy', '!evento123:ejemplo.org', 'matrix']),
    ];
    final valid = <Event>[ap];
    for (var i = 0; i < others.length; i++) {
      final ev = Event.create(
        beto,
        kind: 1,
        content: 'puenteado ${others[i].$1}',
        tags: [others[i].$2],
        createdAt: now + 1 + i,
      );
      expect((await publish(cBeto, ev))[2], isTrue, reason: others[i].$1);
      m = await cReader.next();
      expect(m[2]['id'], ev.id, reason: others[i].$1);
      valid.add(ev);
    }

    // In another kind too: proxy is not only kind 1.
    final article = Event.create(
      ana,
      kind: 30023,
      content: 'artículo puenteado',
      tags: [
        ['d', 'puenteado'],
        ['title', 'Puenteado'],
        ['proxy', 'https://ejemplo.org/articulo/1', 'web'],
      ],
      createdAt: now + 10,
    );
    expect((await publish(cAna, article))[2], isTrue);
    m = await cReader.next();
    expect(m[2]['id'], article.id);
    valid.add(article);
    cReader.send(['CLOSE', 'vivo']);
    print(
      'live: activitypub/atproto/rss/web/custom '
      'y artículo 30023',
    );

    // Without proxy gets in anyway: it is a regular Nostr event.
    final common = Event.create(
      beto,
      kind: 1,
      content: 'nota común',
      createdAt: now + 11,
    );
    expect((await publish(cBeto, common))[2], isTrue);
    valid.add(common);

    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [1, 30023],
    });
    expect(
      r.events.map((e) => e['id']).toSet(),
      valid.map((e) => e.id).toSet(),
    );
    print('REQ kinds 1/30023: ${valid.length} stored');

    // Invalid shape: neither gets in nor is stored.
    final invalid = <(String, List<List<String>>)>[
      (
        'proxy duplicado',
        [
          ['proxy', 'https://ejemplo.org/1', 'web'],
          ['proxy', 'https://ejemplo.org/2', 'web'],
        ],
      ),
      (
        'sin protocolo',
        [
          ['proxy', 'https://ejemplo.org/1'],
        ],
      ),
      (
        'cuarto elemento',
        [
          ['proxy', 'https://ejemplo.org/1', 'web', 'extra'],
        ],
      ),
      (
        'protocolo vacío',
        [
          ['proxy', 'https://ejemplo.org/1', ''],
        ],
      ),
      (
        'protocolo con mayúscula',
        [
          ['proxy', 'https://ejemplo.org/1', 'ActivityPub'],
        ],
      ),
      (
        'activitypub id no URL',
        [
          ['proxy', 'objeto-123', 'activitypub'],
        ],
      ),
      (
        'activitypub ftp',
        [
          ['proxy', 'ftp://ejemplo.org/objeto/1', 'activitypub'],
        ],
      ),
      (
        'web sin host',
        [
          ['proxy', 'https:///status/20', 'web'],
        ],
      ),
      (
        'web con credenciales',
        [
          ['proxy', 'https://user:secreto@ejemplo.org/1', 'web'],
        ],
      ),
      (
        'web con espacios',
        [
          ['proxy', 'https://ejemplo.org/con espacio', 'web'],
        ],
      ),
      (
        'rss sin fragmento guid',
        [
          ['proxy', 'https://ejemplo.org/feed.xml', 'rss'],
        ],
      ),
      (
        'rss fragmento vacío',
        [
          ['proxy', 'https://ejemplo.org/feed.xml#', 'rss'],
        ],
      ),
      (
        'atproto no AT URI',
        [
          ['proxy', 'https://bsky.app/profile/x/post/1', 'atproto'],
        ],
      ),
      (
        'atproto autoridad mala',
        [
          ['proxy', 'at://sinpuntos/app.bsky.feed.post/1', 'atproto'],
        ],
      ),
      (
        'atproto parte vacía',
        [
          ['proxy', 'at://did:plc:abc123//rkey1', 'atproto'],
        ],
      ),
      (
        'atproto con query',
        [
          ['proxy', 'at://did:plc:abc123/app.bsky.feed.post/1?x=1', 'atproto'],
        ],
      ),
      (
        'custom id vacío',
        [
          ['proxy', '', 'matrix'],
        ],
      ),
      (
        'custom id con espacios',
        [
          ['proxy', 'id con espacios', 'matrix'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, tags) = invalid[i];
      final ev = Event.create(
        ana,
        kind: 1,
        content: 'puente roto',
        tags: tags,
        createdAt: now + 20 + i,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-48'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [1, 30023],
    });
    expect(
      r.events.map((e) => e['id']).toSet(),
      valid.map((e) => e.id).toSet(),
    );
    print('only the ${valid.length} valid ones stored');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(48));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
