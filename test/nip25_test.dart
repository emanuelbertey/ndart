// NIP-25 reactions test over WebSocket: like `+`, dislike `-` and
// custom emoji `:shortcode:` to a note (e/p/k), reaction to
// addressable with `a` tag, external kind 17 with k/i, live
// broadcast by `#e`, REQ `#e`/`#a`/`#i` and rejections (kind 7 without e,
// broken e/p/k/a, shortcode without emoji tag, kind 17 without i).
// NIP-11 declares 25.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-25: kind 7 reactions and external kind 17', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final reader = await rt.connect();

    final note = Event.create(
      ana,
      kind: 1,
      content: 'mate amargo para todos',
      createdAt: now,
    );
    expect((await publish(cAna, note))[2], isTrue);

    // Reader subscribed to reactions to the note: stays alive.
    reader.send([
      'REQ',
      'reacciones',
      {
        'kinds': [7],
        '#e': [note.id],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');

    Event reaction(
      NostrKeys who,
      String content,
      int dt, {
      List<List<String>> extra = const [],
    }) => Event.create(
      who,
      kind: 7,
      content: content,
      tags: [
        ['e', note.id, '', ana.publicKey],
        ['p', ana.publicKey],
        ['k', '1'],
        ...extra,
      ],
      createdAt: now + dt,
    );

    final like = reaction(beto, '+', 1);
    expect((await publish(cBeto, like))[2], isTrue);
    final live = await reader.next();
    print('live #e: ${live[0]} ${live[2]['content']}');
    expect(live[2]['id'], like.id);

    final dislike = reaction(carla, '-', 2);
    expect((await publish(await rt.connect(), dislike))[2], isTrue);
    expect((await reader.next())[2]['id'], dislike.id);

    final custom = reaction(
      beto,
      ':mate:',
      3,
      extra: [
        ['emoji', 'mate', 'https://ejemplo.test/mate.png'],
      ],
    );
    expect((await publish(cBeto, custom))[2], isTrue);
    expect((await reader.next())[2]['id'], custom.id);
    reader.send(['CLOSE', 'reacciones']);

    // Addressable kind 30023: reaction with a + e.
    final article = Event.create(
      ana,
      kind: 30023,
      content: '# Mate',
      tags: [
        ['d', 'mate'],
      ],
      createdAt: now + 4,
    );
    expect((await publish(cAna, article))[2], isTrue);
    final coord = '30023:${ana.publicKey}:mate';
    final aArticle = Event.create(
      beto,
      kind: 7,
      content: '🧉',
      tags: [
        ['e', article.id],
        ['a', coord],
        ['p', ana.publicKey],
        ['k', '30023'],
      ],
      createdAt: now + 5,
    );
    expect((await publish(cBeto, aArticle))[2], isTrue);

    // External kind 17: k type + i identifier (NIP-73).
    final external = Event.create(
      carla,
      kind: 17,
      content: '⭐',
      tags: [
        ['k', 'web'],
        ['i', 'https://ejemplo.test/mate'],
      ],
      createdAt: now + 6,
    );
    expect((await publish(await rt.connect(), external))[2], isTrue);

    // REQ #e brings the three to the note; #a the article one; #i the external.
    var r = await reqUntilEose(reader, 'q-e', {
      'kinds': [7],
      '#e': [note.id],
    });
    print(
      'reactions to the note: '
      '${r.events.map((e) => e['content']).toList()}',
    );
    expect(r.events.map((e) => e['id']).toSet(), {
      like.id,
      dislike.id,
      custom.id,
    });
    r = await reqUntilEose(reader, 'q-a', {
      'kinds': [7],
      '#a': [coord],
    });
    expect(r.events.map((e) => e['id']), [aArticle.id]);
    r = await reqUntilEose(reader, 'q-i', {
      'kinds': [17],
      '#i': ['https://ejemplo.test/mate'],
    });
    expect(r.events.map((e) => e['id']), [external.id]);

    // Rejections: not stored (OK false invalid ... NIP-25).
    final brokenOnes = <Event>[
      Event.create(beto, kind: 7, content: '+', createdAt: now + 7),
      Event.create(
        beto,
        kind: 7,
        content: '+',
        tags: [
          ['e', 'no-hex'],
        ],
        createdAt: now + 8,
      ),
      Event.create(
        beto,
        kind: 7,
        content: '+',
        tags: [
          ['e', note.id],
          ['p', 'no-hex'],
        ],
        createdAt: now + 9,
      ),
      Event.create(
        beto,
        kind: 7,
        content: '+',
        tags: [
          ['e', note.id],
          ['k', 'uno'],
        ],
        createdAt: now + 10,
      ),
      Event.create(
        beto,
        kind: 7,
        content: '+',
        tags: [
          ['e', note.id],
          ['a', 'sin-coordenada'],
        ],
        createdAt: now + 11,
      ),
      Event.create(
        beto,
        kind: 7,
        content: ':mate:',
        tags: [
          ['e', note.id],
        ],
        createdAt: now + 12,
      ),
      Event.create(
        beto,
        kind: 17,
        content: '+',
        tags: [
          ['k', 'web'],
        ],
        createdAt: now + 13,
      ),
    ];
    for (final broken in brokenOnes) {
      final ok = await publish(cBeto, broken);
      print('rejected kind ${broken.kind}: $ok');
      expect(ok[2], isFalse);
      expect(ok[3], contains('NIP-25'));
    }
    // Leniency: kind 7 with only a t hashtag (no e) is
    // accepted and indexed by its t, even though NIP-25
    // officially requires e. Neither e nor t (the first
    // broken one above) is still rejected.
    final topicOnly = Event.create(
      beto,
      kind: 7,
      content: '+',
      tags: [
        ['t', 'bitcoin'],
      ],
      createdAt: now + 14,
    );
    final okTopic = await publish(cBeto, topicOnly);
    expect(okTopic[2], isTrue, reason: '$okTopic');
    r = await reqUntilEose(reader, 'q-t', {
      'kinds': [7],
      '#t': ['bitcoin'],
    });
    expect(r.events.map((e) => e['id']), [topicOnly.id]);

    r = await reqUntilEose(reader, 'q-todas', {
      'kinds': [7, 17],
    });
    expect(
      r.events,
      hasLength(6),
      reason: 'the 5 valid reactions plus the t-only one',
    );

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(25));
  });
}
