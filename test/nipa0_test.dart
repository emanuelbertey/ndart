/// NIP-A0 test over WebSocket: voice message kind 1222
/// (spec example with imeta waveform/duration, voice without
/// imeta with t/g) and reply kind 1244 with NIP-22
/// structure (first level root=parent and nested over another
/// 1244), live and by REQ, thread by `#E` and direct
/// replies by `#e`. Rejections without storing: content that is not
/// a direct URL, imeta from another audio or with non-audio m,
/// 1244 without root/parent/K/P, foreign parent that is neither voice nor
/// comment. NIP-11 declares A0 in supported_nip_extensions
/// (not a number; not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-A0: voice 1222 and reply 1244 (NIP-22)', () async {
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
        'kinds': [1222, 1244]
      }
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // Spec example: content .mp4 URL + imeta with the
    // same url, waveform and duration.
    const urlRoot =
        'https://blossom.primal.net/5fe7df0e46ee6b14b5a8b8b92939e84e3ca5e3950eb630299742325d5ed9891b.mp4';
    final root = Event.create(ana,
        kind: 1222,
        content: urlRoot,
        tags: [
          [
            'imeta',
            'url $urlRoot',
            'm audio/mp4',
            'waveform 0 7 35 8 100 100 49 8 4 16 8 10 7 2 20 10',
            'duration 8',
          ],
        ],
        createdAt: now);
    expect((await publish(cAna, root))[2], isTrue);
    var m = await cReader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], root.id);
    expect(m[2]['content'], urlRoot);

    // Without imeta is also valid; other NIP tags (t/g) pass.
    final simple = Event.create(beto,
        kind: 1222,
        content: 'https://example.com/voz.ogg',
        tags: [
          ['t', 'saludo'],
          ['g', 'u4pruydqqvj'],
        ],
        createdAt: now + 1);
    expect((await publish(cBeto, simple))[2], isTrue);
    m = await cReader.next();
    expect(m[2]['id'], simple.id);

    // First-level reply 1244: root = parent = Ana
    // voice, uppercase and lowercase (NIP-22).
    final response = Event.create(beto,
        kind: 1244,
        content: 'https://example.com/respuesta.m4a',
        tags: [
          ['E', root.id, '', ana.publicKey],
          ['K', '1222'],
          ['P', ana.publicKey],
          ['e', root.id, '', ana.publicKey],
          ['k', '1222'],
          ['p', ana.publicKey],
        ],
        createdAt: now + 2);
    expect((await publish(cBeto, response))[2], isTrue);
    m = await cReader.next();
    expect(m[2]['id'], response.id);

    // Nested: root is still Ana voice, parent is
    // Beto 1244 reply.
    final nested = Event.create(ana,
        kind: 1244,
        content: 'https://example.com/otra.m4a',
        tags: [
          ['E', root.id, '', ana.publicKey],
          ['K', '1222'],
          ['P', ana.publicKey],
          ['e', response.id, '', beto.publicKey],
          ['k', '1244'],
          ['p', beto.publicKey],
          [
            'imeta',
            'url https://example.com/otra.m4a',
            'duration 3',
          ],
        ],
        createdAt: now + 3);
    expect((await publish(cAna, nested))[2], isTrue);
    m = await cReader.next();
    expect(m[2]['id'], nested.id);
    cReader.send(['CLOSE', 'vivo']);
    print('live: spec root, simple, reply and nested');

    // Whole thread by #E; direct to the root by #e.
    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [1244],
      '#E': [root.id]
    });
    expect(r.events.map((e) => e['id']).toSet(), {response.id, nested.id});
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [1244],
      '#e': [root.id]
    });
    expect(r.events.map((e) => e['id']), [response.id]);
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [1222, 1244]
    });
    expect(r.events.map((e) => e['id']).toSet(),
        {root.id, simple.id, response.id, nested.id});
    print('REQ #E thread: 2; #e direct: 1; kinds: 4');

    // Invalid shape: neither gets in nor is stored.
    final invalid = <(String, int, String, List<List<String>>)>[
      ('content texto', 1222, 'escuchá esto', []),
      ('content empty', 1222, '', []),
      ('content URL with text', 1222, 'mirá https://example.com/voz.m4a', []),
      ('content not http', 1222, 'ftp://example.com/voz.m4a', []),
      (
        'imeta de otro audio',
        1222,
        'https://example.com/voz.m4a',
        [
          [
            'imeta',
            'url https://example.com/otro.m4a',
            'duration 3',
          ],
        ]
      ),
      (
        'imeta m de imagen',
        1222,
        'https://example.com/voz.m4a',
        [
          [
            'imeta',
            'url https://example.com/voz.m4a',
            'm image/jpeg',
          ],
        ]
      ),
      (
        '1244 sin raíz',
        1244,
        'https://example.com/r.m4a',
        [
          ['e', root.id, '', ana.publicKey],
          ['k', '1222'],
          ['p', ana.publicKey],
        ]
      ),
      (
        '1244 sin padre',
        1244,
        'https://example.com/r.m4a',
        [
          ['E', root.id, '', ana.publicKey],
          ['K', '1222'],
          ['P', ana.publicKey],
        ]
      ),
      (
        '1244 sin K',
        1244,
        'https://example.com/r.m4a',
        [
          ['E', root.id, '', ana.publicKey],
          ['P', ana.publicKey],
          ['e', root.id, '', ana.publicKey],
          ['k', '1222'],
          ['p', ana.publicKey],
        ]
      ),
      (
        '1244 sin P',
        1244,
        'https://example.com/r.m4a',
        [
          ['E', root.id],
          ['K', '1222'],
          ['e', root.id, '', ana.publicKey],
          ['k', '1222'],
          ['p', ana.publicKey],
        ]
      ),
      (
        '1244 padre nota ajena',
        1244,
        'https://example.com/r.m4a',
        [
          ['E', root.id, '', ana.publicKey],
          ['K', '1222'],
          ['P', ana.publicKey],
          ['e', simple.id, '', beto.publicKey],
          ['k', '1'],
          ['p', beto.publicKey],
        ]
      ),
      (
        '1244 e no hex64',
        1244,
        'https://example.com/r.m4a',
        [
          ['E', root.id, '', ana.publicKey],
          ['K', '1222'],
          ['P', ana.publicKey],
          ['e', 'no-es-id'],
          ['k', '1222'],
          ['p', ana.publicKey],
        ]
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, kind, content, tags) = invalid[i];
      final ev = Event.create(ana,
          kind: kind, content: content, tags: tags, createdAt: now + 10 + i);
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-A0'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [1222, 1244]
    });
    expect(r.events.map((e) => e['id']).toSet(),
        {root.id, simple.id, response.id, nested.id});
    print('only the 4 valid ones stored');

    final info = await rt.info11();
    print('supported_nip_extensions: '
        '${info['supported_nip_extensions']}');
    expect(info['supported_nip_extensions'], contains('A0'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
