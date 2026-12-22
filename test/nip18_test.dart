// NIP-18 reposts test over WebSocket: kind 6 of a kind 1 note with
// embedded JSON (live broadcast by `#e`, REQ `#e`/`#p`), kind 6
// with empty content, generic kind 16 of a 30023 article with
// `k`/`a`, quote repost kind 1 with `q` tag (REQ `#q`) and rejections:
// without `e`, broken `e`, fake relay URL, embedded that is not the
// `e` tag one, kind 6 embedding non-kind-1, kind 16 of kind 1, kind 16
// of replaceable without `a` or JSON, broken `q`. Rejected stuff is not
// stored. NIP-11 declares 18.
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-18: kind 6/16 reposts and q quote', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final reader = await rt.connect();

    final note = Event.create(
      ana,
      kind: 1,
      content: 'nota para repostear',
      createdAt: now,
    );
    expect((await publish(cAna, note))[2], isTrue);

    // Reader subscribed to reposts of the note: stays alive.
    reader.send([
      'REQ',
      'reposts',
      {
        'kinds': [6, 16],
        '#e': [note.id],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');

    // Kind 6 with embedded JSON and relay URL in the e tag.
    final repost = Event.create(
      beto,
      kind: 6,
      content: jsonEncode(note.toJson()),
      tags: [
        ['e', note.id, rt.url],
        ['p', ana.publicKey],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cBeto, repost))[2], isTrue);
    final live = await reader.next();
    print('live #e: kind ${live[2]['kind']} from ${live[2]['pubkey']}');
    expect(live[2]['id'], repost.id);
    reader.send(['CLOSE', 'reposts']);

    // Kind 6 with empty content is also valid (spec: MAY be empty).
    final repostEmpty = Event.create(
      beto,
      kind: 6,
      content: '',
      tags: [
        ['e', note.id, rt.url],
        ['p', ana.publicKey],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cBeto, repostEmpty))[2], isTrue);

    // REQ #e brings both reposts; #p by original author too.
    var r = await reqUntilEose(reader, 'q-e', {
      'kinds': [6],
      '#e': [note.id],
    });
    expect(
      r.events.map((e) => e['id']),
      containsAll([repost.id, repostEmpty.id]),
    );
    r = await reqUntilEose(reader, 'q-p', {
      'kinds': [6],
      '#p': [ana.publicKey],
    });
    expect(r.events, hasLength(2));

    // Generic kind 16: 30023 article with k + a + embedded JSON.
    final article = Event.create(
      ana,
      kind: 30023,
      content: '# Mate',
      tags: [
        ['d', 'mate'],
        ['title', 'Mate'],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cAna, article))[2], isTrue);
    final coord = '30023:${ana.publicKey}:mate';
    final generic = Event.create(
      beto,
      kind: 16,
      content: jsonEncode(article.toJson()),
      tags: [
        ['e', article.id, rt.url],
        ['p', ana.publicKey],
        ['k', '30023'],
        ['a', coord],
      ],
      createdAt: now + 4,
    );
    expect((await publish(cBeto, generic))[2], isTrue);
    r = await reqUntilEose(reader, 'q-a', {
      'kinds': [16],
      '#a': [coord],
    });
    expect(r.events.map((e) => e['id']), [generic.id]);
    r = await reqUntilEose(reader, 'q-k', {
      'kinds': [16],
      '#k': ['30023'],
    });
    expect(r.events.map((e) => e['id']), [generic.id]);

    // Quote repost: kind 1 with q to the note, REQ #q brings it.
    final quote = Event.create(
      beto,
      kind: 1,
      content: 'esto, tal cual',
      tags: [
        ['q', note.id, rt.url, ana.publicKey],
      ],
      createdAt: now + 5,
    );
    expect((await publish(cBeto, quote))[2], isTrue);
    r = await reqUntilEose(reader, 'q-q', {
      'kinds': [1],
      '#q': [note.id],
    });
    expect(r.events.map((e) => e['id']), [quote.id]);

    // Rejections: none is stored (count does not change).
    final beforeCount = rt.store.totalCount;
    Future<void> rejects(Event e, String hint) async {
      final ok = await publish(cBeto, e);
      print('rejects ($hint) -> $ok');
      expect(ok[2], isFalse, reason: '$ok');
      expect(ok[3], contains('NIP-18'), reason: '$ok');
    }

    await rejects(
      Event.create(beto, kind: 6, content: '', createdAt: now + 6),
      'kind 6 sin e',
    );
    await rejects(
      Event.create(
        beto,
        kind: 6,
        content: '',
        tags: [
          ['e', 'no-es-hex'],
        ],
        createdAt: now + 7,
      ),
      'e roto',
    );
    await rejects(
      Event.create(
        beto,
        kind: 6,
        content: '',
        tags: [
          ['e', note.id, 'https://no-es-relay.test'],
        ],
        createdAt: now + 8,
      ),
      'URL de relay trucha',
    );
    // Embedded different from the e tag: the embedded note is another.
    final other = Event.create(
      ana,
      kind: 1,
      content: 'otra nota',
      createdAt: now + 9,
    );
    await rejects(
      Event.create(
        beto,
        kind: 6,
        content: jsonEncode(other.toJson()),
        tags: [
          ['e', note.id, rt.url],
        ],
        createdAt: now + 10,
      ),
      'embebido != tag e',
    );
    // Kind 6 embedding an article (not kind 1).
    await rejects(
      Event.create(
        beto,
        kind: 6,
        content: jsonEncode(article.toJson()),
        tags: [
          ['e', article.id, rt.url],
        ],
        createdAt: now + 11,
      ),
      'kind 6 de no-kind-1',
    );
    // Kind 16 reposting kind 1.
    await rejects(
      Event.create(
        beto,
        kind: 16,
        content: jsonEncode(note.toJson()),
        tags: [
          ['e', note.id, rt.url],
          ['k', '1'],
        ],
        createdAt: now + 12,
      ),
      'kind 16 de kind 1',
    );
    // Kind 16 of addressable without a and without embedded JSON.
    await rejects(
      Event.create(
        beto,
        kind: 16,
        content: '',
        tags: [
          ['e', article.id, rt.url],
          ['k', '30023'],
        ],
        createdAt: now + 13,
      ),
      'kind 16 reemplazable sin a ni JSON',
    );
    // Content that is not JSON.
    await rejects(
      Event.create(
        beto,
        kind: 6,
        content: 'esto no es el JSON',
        tags: [
          ['e', note.id, rt.url],
        ],
        createdAt: now + 14,
      ),
      'content no JSON',
    );
    // Broken q in a regular note.
    await rejects(
      Event.create(
        beto,
        kind: 1,
        content: 'cita rota',
        tags: [
          ['q', 'no-es-hex'],
        ],
        createdAt: now + 15,
      ),
      'q roto',
    );
    expect(
      rt.store.totalCount,
      beforeCount,
      reason: 'a rejected repost was stored',
    );

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(18));
  });
}
