// NIP-30 test over WebSocket: custom emoji in 30030 set, kind 1
// note with two `:shortcode:` (one with set address),
// kind 0 profile and kind 1111 comment with `emoji` tag, all
// live and by REQ; `:shortcode:` without tag is text and gets in.
// Rejections without storing: shortcode with dot/empty, without URL,
// ftp URL/without host/with space, set that is not 30030/non-hex
// pubkey/without `d`, fifth element and repeated shortcode;
// broken kind 0 does not clobber the valid profile. NIP-11 declares 30
// (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-30: custom emoji kind 0/1/1111/30030', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final reader = await rt.connect();

    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [0, 1, 1111, 30030],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');

    // Beto emoji set (30030, NIP-51) with two items.
    final set = Event.create(
      beto,
      kind: 30030,
      content: '',
      tags: [
        ['d', 'mates'],
        ['emoji', 'mate', 'https://ejemplo.test/mate.png'],
        ['emoji', 'termo-2', 'https://ejemplo.test/termo.png'],
      ],
      createdAt: now,
    );
    expect((await publish(cBeto, set))[2], isTrue);
    expect((await reader.next())[2]['id'], set.id);

    // Ana note: one emoji from the set (with its 30030 address)
    // and another loose one, as in the spec example.
    final note = Event.create(
      ana,
      kind: 1,
      content: 'hola :mate: y :wave_2:',
      tags: [
        [
          'emoji',
          'mate',
          'https://ejemplo.test/mate.png',
          '30030:${beto.publicKey}:mates',
        ],
        ['emoji', 'wave_2', 'https://ejemplo.test/wave.gif'],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cAna, note))[2], isTrue);
    expect((await reader.next())[2]['id'], note.id);

    // Kind 0 profile: name carries :shortcode: and its tag.
    final profile = Event.create(
      beto,
      kind: 0,
      content: jsonEncode({'name': 'Beto :soapbox:'}),
      tags: [
        ['emoji', 'soapbox', 'https://ejemplo.test/soapbox.png'],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cBeto, profile))[2], isTrue);
    expect((await reader.next())[2]['id'], profile.id);

    // Kind 1111 comment on an external URL, with emoji.
    final comment = Event.create(
      ana,
      kind: 1111,
      content: 'qué lindo :mate:',
      tags: [
        ['I', 'https://ejemplo.test/mate'],
        ['K', 'web'],
        ['i', 'https://ejemplo.test/mate'],
        ['k', 'web'],
        ['emoji', 'mate', 'https://ejemplo.test/mate.png'],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cAna, comment))[2], isTrue);
    expect((await reader.next())[2]['id'], comment.id);
    reader.send(['CLOSE', 'vivo']);
    print('live: 30030 set, note, profile and comment');

    // `:shortcode:` without tag is regular text: gets in anyway.
    final text = Event.create(
      ana,
      kind: 1,
      content: 'a las 12:30: vemos :inventado:',
      createdAt: now + 4,
    );
    expect((await publish(cAna, text))[2], isTrue);

    var r = await reqUntilEose(reader, 'q-todo', {
      'kinds': [0, 1, 1111, 30030],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      set.id,
      note.id,
      profile.id,
      comment.id,
      text.id,
    });
    r = await reqUntilEose(reader, 'q-set', {
      'kinds': [30030],
      '#d': ['mates'],
    });
    expect(r.events.map((e) => e['id']), [set.id]);

    // Rejections: OK false invalid ... NIP-30 and not stored.
    final invalid = <(String, List<List<String>>)>[
      (
        'shortcode con punto',
        [
          ['emoji', 'ma.te', 'https://ejemplo.test/m.png'],
        ],
      ),
      (
        'shortcode vacío',
        [
          ['emoji', '', 'https://ejemplo.test/m.png'],
        ],
      ),
      (
        'sin URL',
        [
          ['emoji', 'mate'],
        ],
      ),
      (
        'URL ftp',
        [
          ['emoji', 'mate', 'ftp://ejemplo.test/m.png'],
        ],
      ),
      (
        'URL sin host',
        [
          ['emoji', 'mate', 'https:///m.png'],
        ],
      ),
      (
        'URL con espacio',
        [
          ['emoji', 'mate', 'https://ejemplo.test/m m.png'],
        ],
      ),
      (
        'set no 30030',
        [
          [
            'emoji',
            'mate',
            'https://ejemplo.test/m.png',
            '30023:${beto.publicKey}:mates',
          ],
        ],
      ),
      (
        'set pubkey no hex',
        [
          [
            'emoji',
            'mate',
            'https://ejemplo.test/m.png',
            '30030:no-es-hex:mates',
          ],
        ],
      ),
      (
        'set sin d',
        [
          [
            'emoji',
            'mate',
            'https://ejemplo.test/m.png',
            '30030:${beto.publicKey}',
          ],
        ],
      ),
      (
        'quinto elemento',
        [
          ['emoji', 'mate', 'https://ejemplo.test/m.png', '', 'extra'],
        ],
      ),
      (
        'shortcode repetido',
        [
          ['emoji', 'mate', 'https://ejemplo.test/a.png'],
          ['emoji', 'mate', 'https://ejemplo.test/b.png'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final ev = Event.create(
        ana,
        kind: 1,
        content: ':mate:',
        tags: invalid[i].$2,
        createdAt: now + 10 + i,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: invalid[i].$1);
      expect(ok[3], contains('NIP-30'), reason: invalid[i].$1);
      print('rejection ${invalid[i].$1}: ${ok[3]}');
    }

    // Kind 0 with broken emoji does not clobber Beto valid profile.
    final profileBroken = Event.create(
      beto,
      kind: 0,
      content: jsonEncode({'name': 'Beto :soapbox:'}),
      tags: [
        ['emoji', 'soapbox', 'no-es-url'],
      ],
      createdAt: now + 30,
    );
    final ok = await publish(cBeto, profileBroken);
    expect(ok[2], isFalse);
    expect(ok[3], contains('NIP-30'));

    r = await reqUntilEose(reader, 'q-final', {
      'kinds': [0, 1],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      note.id,
      text.id,
      profile.id,
    });
    print('only valid ones stored: note, text and profile');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(30));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
