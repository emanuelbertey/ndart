// NIP-38 statuses test over WebSocket: Ana publishes `general`
// with `r` link (arrives live by `#d`), then `music`
// with spotify: `r` and future `expiration` (coexists with
// general), updates `general` (replaces by author+d, the
// old one is not served), clears it with empty content (also
// replaces) and Beto publishes with `p` link and custom emoji;
// `#d`/`#p`/`#r` filters; rejections without storing (without d, duplicate
// d, d with spaces, two links, r without scheme,
// broken p/e/a, non-ws hint, broken/repeated emoji, expired
// NIP-40); NIP-11 declares 38 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-38: general/music statuses, replacement and clearing', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();

    // The reader listens to general statuses live by #d.
    cReader.send([
      'REQ',
      'estados',
      {
        'kinds': [30315],
        '#d': ['general'],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // 1) general with r link (spec example).
    final general = Event.create(
      ana,
      kind: 30315,
      content: 'Working on a new project',
      tags: [
        ['d', 'general'],
        ['r', 'https://nostr.world'],
      ],
      createdAt: now,
    );
    expect((await publish(cAna, general))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], general.id);
    print('live general status: ${live[2]['content']}');
    cReader.send(['CLOSE', 'estados']);

    // 2) music with spotify: r and future expiration: coexists.
    final music = Event.create(
      ana,
      kind: 30315,
      content: 'Intergalactic - Beastie Boys',
      tags: [
        ['d', 'music'],
        ['r', 'spotify:search:Intergalactic%20-%20Beastie%20Boys'],
        ['expiration', '${now + 3600}'],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cAna, music))[2], isTrue);
    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [30315],
      'authors': [ana.publicKey],
    });
    expect(r.events.map((e) => e['id']).toSet(), {general.id, music.id});

    // 3) Updating general replaces: the old one is not served.
    final general2 = Event.create(
      ana,
      kind: 30315,
      content: 'Out of office',
      tags: [
        ['d', 'general'],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cAna, general2))[2], isTrue);
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [30315],
      '#d': ['general'],
    });
    expect(r.events.map((e) => e['id']), [general2.id]);

    // 4) Clearing: empty content replaces the previous one.
    final clean = Event.create(
      ana,
      kind: 30315,
      content: '',
      tags: [
        ['d', 'general'],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cAna, clean))[2], isTrue);
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [30315],
      '#d': ['general'],
    });
    expect(r.events.single['id'], clean.id);
    expect(r.events.single['content'], '');

    // 5) Beto: p link to Ana + custom emoji in content.
    final fromBeto = Event.create(
      beto,
      kind: 30315,
      content: 'Con :wave: Ana',
      tags: [
        ['d', 'general'],
        ['p', ana.publicKey, 'ws://127.0.0.1'],
        ['emoji', 'wave', 'https://example.com/wave.png'],
      ],
      createdAt: now + 4,
    );
    expect((await publish(cBeto, fromBeto))[2], isTrue);
    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [30315],
      '#p': [ana.publicKey],
    });
    expect(r.events.map((e) => e['id']), [fromBeto.id]);
    r = await reqUntilEose(cReader, 'q5', {
      'kinds': [30315],
      '#r': ['spotify:search:Intergalactic%20-%20Beastie%20Boys'],
    });
    expect(r.events.map((e) => e['id']), [music.id]);
    print('#d/#p/#r filters + replacement + clearing: OK');

    // Rejections: none is stored nor clobbers the valid status.
    final invalid = <(String, List<List<String>>, String)>[
      ('without d', [], 'hola'),
      (
        'd duplicado',
        [
          ['d', 'general'],
          ['d', 'music'],
        ],
        'hola',
      ),
      (
        'd con espacios',
        [
          ['d', 'mi estado'],
        ],
        'hola',
      ),
      (
        'dos enlaces',
        [
          ['d', 'general'],
          ['r', 'https://example.com'],
          ['p', ana.publicKey],
        ],
        'hola',
      ),
      (
        'r sin esquema',
        [
          ['d', 'general'],
          ['r', 'example.com'],
        ],
        'hola',
      ),
      (
        'p roto',
        [
          ['d', 'general'],
          ['p', 'xyz'],
        ],
        'hola',
      ),
      (
        'e roto',
        [
          ['d', 'general'],
          ['e', 'xyz'],
        ],
        'hola',
      ),
      (
        'a rota',
        [
          ['d', 'general'],
          ['a', '30315:xyz:general'],
        ],
        'hola',
      ),
      (
        'hint no ws',
        [
          ['d', 'general'],
          ['p', ana.publicKey, 'https://example.com'],
        ],
        'hola',
      ),
      (
        'emoji roto',
        [
          ['d', 'general'],
          ['emoji', 'wave', 'no-es-url'],
        ],
        ':wave:',
      ),
      (
        'emoji repetido',
        [
          ['d', 'general'],
          ['emoji', 'wave', 'https://example.com/a.png'],
          ['emoji', 'wave', 'https://example.com/b.png'],
        ],
        ':wave:',
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, tags, content) = invalid[i];
      final ev = Event.create(
        ana,
        kind: 30315,
        content: content,
        tags: tags,
        createdAt: now + 10 + i,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-38'), reason: name);
      print('rejection $name: ${ok[3]}');
    }
    // Expired: NIP-40 cuts it, does not get in.
    final expired = Event.create(
      ana,
      kind: 30315,
      content: 'tarde',
      tags: [
        ['d', 'music'],
        ['expiration', '${now - 10}'],
      ],
      createdAt: now + 30,
    );
    final okExp = await publish(cAna, expired);
    expect(okExp[2], isFalse);
    expect(okExp[3], contains('NIP-40'));

    // The valid stuff stays intact after the rejections.
    r = await reqUntilEose(cReader, 'q6', {
      'kinds': [30315],
      'authors': [ana.publicKey],
    });
    expect(r.events.map((e) => e['id']).toSet(), {clean.id, music.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(38));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
