// NIP-28 public chat test over WebSocket: Ana creates channel 40
// (arrives live), renames it with 41, Beto and Caro write 42
// (root and reply with p mention) and are queried by channel `#e`;
// Ana hides a message 43 and mutes Caro 44, `#e`/`#p` filters;
// rejections without storing (40 without JSON/name, non-http
// picture, 41 without e/with two e, 42 without content/without root/two root/
// reply=channel/broken p, 43 without e/non-string reason, 44 without p/two
// p); NIP-11 declares 28 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-28: channel 40/41, messages 42, hide 43, mute 44', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final caro = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cCaro = await rt.connect();
    final cReader = await rt.connect();

    cReader.send([
      'REQ',
      'canales',
      {
        'kinds': [40],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // 1) Channel creation (spec example), live.
    final channel = Event.create(
      ana,
      kind: 40,
      content: jsonEncode({
        'name': 'Demo Channel',
        'about': 'A test channel.',
        'picture': 'https://placekitten.com/200/200',
      }),
      createdAt: now,
    );
    expect((await publish(cAna, channel))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], channel.id);
    print('live channel: ${live[2]['content']}');
    cReader.send(['CLOSE', 'canales']);

    // 2) New metadata for the same channel.
    final metadata = Event.create(
      ana,
      kind: 41,
      content: jsonEncode({
        'name': 'Demo Channel Renombrado',
        'about': 'A test channel.',
        'picture': '',
      }),
      tags: [
        ['e', channel.id, rt.url],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cAna, metadata))[2], isTrue);

    // 3) Messages: Beto root and Caro reply mentioning Beto.
    final message = Event.create(
      beto,
      kind: 42,
      content: '¡Hola canal!',
      tags: [
        ['e', channel.id, rt.url, 'root'],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cBeto, message))[2], isTrue);
    final response = Event.create(
      caro,
      kind: 42,
      content: '¡Hola Beto!',
      tags: [
        ['e', channel.id, rt.url, 'root'],
        ['e', message.id, rt.url, 'reply'],
        ['p', beto.publicKey],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cCaro, response))[2], isTrue);
    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [42],
      '#e': [channel.id],
    });
    expect(r.events.map((e) => e['id']).toSet(), {message.id, response.id});
    print('messages by channel #e: ${r.events.length}');

    // 4) Hide Caro message and mute her.
    final conceal = Event.create(
      ana,
      kind: 43,
      content: jsonEncode({'reason': 'spam'}),
      tags: [
        ['e', response.id],
      ],
      createdAt: now + 4,
    );
    expect((await publish(cAna, conceal))[2], isTrue);
    final mute = Event.create(
      ana,
      kind: 44,
      content: jsonEncode({'reason': 'spam'}),
      tags: [
        ['p', caro.publicKey],
      ],
      createdAt: now + 5,
    );
    expect((await publish(cAna, mute))[2], isTrue);
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [43],
      '#e': [response.id],
    });
    expect(r.events.map((e) => e['id']).toSet(), {conceal.id});
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [44],
      '#p': [caro.publicKey],
    });
    expect(r.events.map((e) => e['id']).toSet(), {mute.id});
    print('hide 43 and mute 44 queryable');

    // Rejections: none is stored.
    final invalid = <(String, int, String, List<List<String>>)>[
      ('40 without JSON', 40, 'Demo Channel', []),
      ('40 JSON not an object', 40, '["Demo"]', []),
      ('40 without name', 40, '{"about":"x"}', []),
      ('40 name empty', 40, '{"name":"  "}', []),
      ('40 about not a string', 40, '{"name":"x","about":3}', []),
      ('40 picture not http', 40, '{"name":"x","picture":"ftp://a/b"}', []),
      ('41 without e', 41, '{"name":"x"}', []),
      (
        '41 con dos e',
        41,
        '{"name":"x"}',
        [
          ['e', channel.id],
          ['e', message.id],
        ],
      ),
      (
        '41 e roto',
        41,
        '{"name":"x"}',
        [
          ['e', 'xyz'],
        ],
      ),
      (
        '42 sin content',
        42,
        '',
        [
          ['e', channel.id, rt.url, 'root'],
        ],
      ),
      (
        '42 sin root',
        42,
        'hola',
        [
          ['e', channel.id],
        ],
      ),
      (
        '42 dos root',
        42,
        'hola',
        [
          ['e', channel.id, '', 'root'],
          ['e', message.id, '', 'root'],
        ],
      ),
      (
        '42 reply es el canal',
        42,
        'hola',
        [
          ['e', channel.id, '', 'root'],
          ['e', channel.id, '', 'reply'],
        ],
      ),
      (
        '42 hint no ws',
        42,
        'hola',
        [
          ['e', channel.id, 'https://example.com', 'root'],
        ],
      ),
      (
        '42 p roto',
        42,
        'hola',
        [
          ['e', channel.id, '', 'root'],
          ['p', 'xyz'],
        ],
      ),
      ('43 without e', 43, '{"reason":"spam"}', []),
      (
        '43 reason no string',
        43,
        '{"reason":3}',
        [
          ['e', message.id],
        ],
      ),
      ('44 without p', 44, '{"reason":"spam"}', []),
      (
        '44 dos p',
        44,
        '',
        [
          ['p', beto.publicKey],
          ['p', caro.publicKey],
        ],
      ),
      (
        '44 p roto',
        44,
        '',
        [
          ['p', 'xyz'],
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
      expect(ok[3], contains('NIP-28'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    // The valid stuff stays intact after the rejections.
    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [40, 41, 42, 43, 44],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      channel.id,
      metadata.id,
      message.id,
      response.id,
      conceal.id,
      mute.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(28));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
