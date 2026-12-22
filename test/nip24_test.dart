// NIP-24 test over WebSocket: complete kind 0 profile
// (display_name/website/banner/bot/birthday) arrives live and
// replaces the previous one; partial birthday and deprecated fields
// displayName/username are accepted; note with lowercase t tag
// and http(s) r is queried by #t; status 30315 with r
// spotify: keeps getting in (NIP-38 sense). Rejections without
// storing or clobbering the valid profile: kind 0 non-JSON / non-
// object, text field non-string, website/banner/picture non-
// URL, bot non-boolean, birthday non-object / extra key /
// month 13 / February 30 / non-integer year, t with space /
// empty, r non-http(s). Hashtag with uppercase gets in and is
// searched by #t in any capitalization (nostr.watch audit
// regression 2026-12-17). NIP-11 declares 24 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-24: kind 0 metadata and t/r tags', () async {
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
      'perfiles',
      {
        'kinds': [0],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // 1) Complete profile with the NIP-24 extra fields.
    final profile = Event.create(
      ana,
      kind: 0,
      content: jsonEncode({
        'name': 'ana',
        'display_name': 'Ana 🌻',
        'about': 'primera usuaria',
        'picture': 'https://example.com/ana.png',
        'website': 'https://example.com',
        'banner': 'https://example.com/banner.jpg',
        'bot': false,
        'birthday': {'year': 1990, 'month': 5, 'day': 17},
        'nip05': 'ana@example.com',
        'campo_futuro': {'lo': 'que sea'},
      }),
      createdAt: now,
    );
    expect((await publish(cAna, profile))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], profile.id);
    print('live profile: ${live[2]['content']}');
    cReader.send(['CLOSE', 'perfiles']);

    // 2) Partial birthday (only month/day) and deprecated: get in.
    final profileBeto = Event.create(
      beto,
      kind: 0,
      content: jsonEncode({
        'name': 'beto',
        'displayName': 'Beto',
        'username': 'beto',
        'bot': true,
        'birthday': {'month': 12, 'day': 25},
      }),
      createdAt: now + 1,
    );
    expect((await publish(cBeto, profileBeto))[2], isTrue);

    // 3) Generic tags: lowercase t + web r in a note.
    final note = Event.create(
      ana,
      kind: 1,
      content: 'miren esto #nostr',
      tags: [
        ['t', 'nostr'],
        ['r', 'https://example.com/articulo'],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cAna, note))[2], isTrue);
    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [1],
      '#t': ['nostr'],
    });
    expect(r.events.map((e) => e['id']), [note.id]);
    print('note by #t: ${r.events.length}');

    // 4) r with another sense (NIP-38): spotify: in 30315 gets in.
    final state = Event.create(
      ana,
      kind: 30315,
      content: 'Intergalactic - Beastie Boys',
      tags: [
        ['d', 'music'],
        ['r', 'spotify:search:Intergalactic'],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cAna, state))[2], isTrue);

    // 5) Rejections: not stored nor clobber Ana profile.
    final invalid = <(String, int, String, List<List<String>>)>[
      ('kind0 not JSON', 0, 'hola', []),
      ('kind0 not an object', 0, '["ana"]', []),
      ('name not a string', 0, '{"name": 42}', []),
      ('display_name not a string', 0, '{"display_name": true}', []),
      ('website not a URL', 0, '{"website": "example.com"}', []),
      ('banner not http', 0, '{"banner": "ftp://example.com/b.jpg"}', []),
      ('picture not a URL', 0, '{"picture": "ana.png"}', []),
      ('bot not boolean', 0, '{"bot": "si"}', []),
      ('birthday not an object', 0, '{"birthday": "1990-05-17"}', []),
      (
        'birthday clave extra',
        0,
        '{"birthday": {"year": 1990, "hour": 3}}',
        [],
      ),
      ('birthday mes 13', 0, '{"birthday": {"month": 13}}', []),
      (
        'birthday 30 de febrero',
        0,
        '{"birthday": {"year": 1990, "month": 2, "day": 30}}',
        [],
      ),
      ('birthday non-integer year', 0, '{"birthday": {"year": 1990.5}}', []),
      (
        't con espacio',
        1,
        'hola',
        [
          ['t', 'fin de año'],
        ],
      ),
      (
        't vacío',
        1,
        'hola',
        [
          ['t', ''],
        ],
      ),
      (
        'r no http',
        1,
        'hola',
        [
          ['r', 'example.com'],
        ],
      ),
      (
        'r ws',
        1,
        'hola',
        [
          ['r', 'wss://relay.example.com'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, kind, content, tags) = invalid[i];
      final ev = Event.create(
        ana,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: now + 10 + i,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-24'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    // Ana valid profile is still the stored one.
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [0],
      'authors': [ana.publicKey],
    });
    expect(r.events.map((e) => e['id']), [profile.id]);
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [1],
    });
    expect(r.events.map((e) => e['id']), [note.id]);

    // 6) Hashtag with uppercase: gets in (NIP-24 obliges the
    // client, not rejecting at the relay) and #t finds it
    // in lowercase and uppercase.
    final noteUpper = Event.create(
      ana,
      kind: 1,
      content: 'hola #Bitcoin',
      tags: [
        ['t', 'Bitcoin'],
      ],
      createdAt: now + 40,
    );
    expect((await publish(cAna, noteUpper))[2], isTrue);
    for (final value in ['bitcoin', 'Bitcoin', 'BITCOIN']) {
      r = await reqUntilEose(cReader, 'q-$value', {
        'kinds': [1],
        '#t': [value],
      });
      expect(r.events.map((e) => e['id']), [noteUpper.id], reason: '#t $value');
    }

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(24));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
