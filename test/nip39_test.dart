// NIP-39 external identities test over WebSocket: Ana publishes
// her kind 10011 with the spec example claims
// (github/twitter/mastodon/telegram) plus bluesky, discord, an
// unknown platform and an `i` tag with extra value; arrives
// live and is queried by kind/author and by `#i` filter. The new
// list replaces the previous one (replaceable) and one without `i`
// tags removes the claims. Beto publishes mastodon with port.
// An `i` tag in a kind 1 note (NIP-73) is untouched. Rejections
// without storing or clobbering the valid list: non-empty content, `i`
// tag without proof/without `:`/empty identity/uppercase
// platform, broken user or proof in each spec platform
// and repeated claim (also changing case); NIP-11
// declares 39 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-39: claims, replacement, removal and #i filter', () async {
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
      'identidades',
      {
        'kinds': [10011],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // Spec example + bluesky/discord/unknown/extra.
    final complete = Event.create(
      ana,
      kind: 10011,
      content: '',
      tags: [
        ['i', 'github:semisol', '9721ce4ee4fceb91c9711ca2a6c9a5ab'],
        ['i', 'twitter:semisol_public', '1619358434134196225', 'extra'],
        ['i', 'mastodon:bitcoinhackers.org/@semisol', '109775066355589974'],
        ['i', 'telegram:1087295469', 'nostrdirectory/770'],
        ['i', 'bluesky:alice.bsky.social', '3jzfcijpj2z2a'],
        [
          'i',
          'discord:alice_42',
          '111111111111111111/222222222222222222/333333333333333333',
        ],
        ['i', 'codeberg:alice', 'prueba-123'],
      ],
      createdAt: now,
    );
    expect((await publish(cAna, complete))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], complete.id);
    print('live kind 10011 with 7 claims: OK');
    cReader.send(['CLOSE', 'identidades']);

    // Beto: mastodon with port in the instance.
    final fromBeto = Event.create(
      beto,
      kind: 10011,
      content: '',
      tags: [
        ['i', 'mastodon:example.com:8443/@beto', '109775066355589975'],
        ['i', 'github:beto-dev', 'aabbccddeeff00112233445566778899'],
      ],
      createdAt: now + 10,
    );
    expect((await publish(cBeto, fromBeto))[2], isTrue);

    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [10011],
      '#i': ['github:semisol'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {complete.id});
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [10011],
      'authors': [beto.publicKey],
    });
    expect(r.events.map((e) => e['id']).toSet(), {fromBeto.id});
    print('#i and author filters: OK');

    // i tag in kind 1 is NIP-73, not validated as NIP-39.
    final note = Event.create(
      ana,
      kind: 1,
      content: 'leyendo este libro',
      tags: [
        ['i', 'isbn:9788401032715'],
        ['k', 'isbn'],
      ],
      createdAt: now + 20,
    );
    expect((await publish(cAna, note))[2], isTrue);

    // Replacement: the new list clobbers the previous one.
    final updated = Event.create(
      ana,
      kind: 10011,
      content: '',
      tags: [
        ['i', 'github:semisol', '0123456789abcdef0123456789abcdef'],
      ],
      createdAt: now + 30,
    );
    expect((await publish(cAna, updated))[2], isTrue);
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [10011],
      'authors': [ana.publicKey],
    });
    expect(r.events.map((e) => e['id']).toSet(), {updated.id});
    print('10011 list replacement: OK');

    // Rejections: invalid shape neither stored nor clobbers the valid one.
    List<List<String>> withTag(List<String> tag) => [
      ['i', 'github:semisol', '9721ce4ee4fceb91c9711ca2a6c9a5ab'],
      tag,
    ];
    final invalid = <(String, String, List<List<String>>)>[
      (
        'content not empty',
        'mis identidades',
        withTag(['i', 'twitter:ana', '123']),
      ),
      (
        'i sin prueba',
        '',
        [
          ['i', 'github:semisol'],
        ],
      ),
      (
        'i sin dos puntos',
        '',
        [
          ['i', 'githubsemisol', '9721ce4e'],
        ],
      ),
      (
        'identidad vacía',
        '',
        [
          ['i', 'github:', '9721ce4e'],
        ],
      ),
      (
        'plataforma con mayúscula',
        '',
        [
          ['i', 'GitHub:semisol', '9721ce4e'],
        ],
      ),
      (
        'github usuario con guión final',
        '',
        [
          ['i', 'github:semisol-', '9721ce4e'],
        ],
      ),
      (
        'github prueba no hex',
        '',
        [
          ['i', 'github:semisol', 'no-es-un-gist!'],
        ],
      ),
      (
        'twitter usuario con guión',
        '',
        [
          ['i', 'twitter:semi-sol', '1619358434134196225'],
        ],
      ),
      (
        'twitter prueba no numérica',
        '',
        [
          ['i', 'twitter:semisol', 'tweet-123'],
        ],
      ),
      (
        'mastodon sin @',
        '',
        [
          ['i', 'mastodon:bitcoinhackers.org/semisol', '109775066355589974'],
        ],
      ),
      (
        'mastodon puerto roto',
        '',
        [
          ['i', 'mastodon:example.com:99999/@semisol', '109775066355589974'],
        ],
      ),
      (
        'telegram identidad no numérica',
        '',
        [
          ['i', 'telegram:semisol', 'nostrdirectory/770'],
        ],
      ),
      (
        'telegram prueba sin canal',
        '',
        [
          ['i', 'telegram:1087295469', '770'],
        ],
      ),
      (
        'bluesky con @',
        '',
        [
          ['i', 'bluesky:@alice.bsky.social', '3jzfcijpj2z2a'],
        ],
      ),
      (
        'bluesky prueba con barra',
        '',
        [
          ['i', 'bluesky:alice.bsky.social', 'post/3jzfcijpj2z2a'],
        ],
      ),
      (
        'discord prueba incompleta',
        '',
        [
          ['i', 'discord:alice_42', '111111111111111111/222222222222222222'],
        ],
      ),
      (
        'desconocida con espacios',
        '',
        [
          ['i', 'codeberg:alice bob', 'prueba-123'],
        ],
      ),
      (
        'reclamo repetido',
        '',
        withTag(['i', 'github:semisol', '0123456789abcdef0123456789abcdef']),
      ),
      (
        'reclamo repetido con otro caso',
        '',
        withTag(['i', 'github:SemiSol', '0123456789abcdef0123456789abcdef']),
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, content, tags) = invalid[i];
      final ev = Event.create(
        ana,
        kind: 10011,
        content: content,
        tags: tags,
        createdAt: now + 100 + i,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-39'), reason: name);
      print('rejection $name: ${ok[3]}');
    }
    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [10011],
      'authors': [ana.publicKey],
    });
    expect(r.events.map((e) => e['id']).toSet(), {updated.id});

    // Empty list: removes Ana claims, Beto stays.
    final withdrawal = Event.create(
      ana,
      kind: 10011,
      content: '',
      tags: [],
      createdAt: now + 200,
    );
    expect((await publish(cAna, withdrawal))[2], isTrue);
    r = await reqUntilEose(cReader, 'q5', {
      'kinds': [10011],
    });
    expect(r.events.map((e) => e['id']).toSet(), {withdrawal.id, fromBeto.id});
    print('removal with empty list: OK');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(39));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
