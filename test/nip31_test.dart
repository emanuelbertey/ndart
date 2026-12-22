// NIP-31 test over WebSocket: `alt` tag with readable summary
// in a custom kind unknown to a kind 1 client, live
// and by REQ as published; custom kind without `alt`
// gets in anyway (it is a client SHOULD, not a relay
// requirement, and the spec is marked unrecommended); long
// summary gets in (short is a recommendation without number). Rejections
// without storing: duplicate `alt`, without value, with third
// element, empty, only spaces and with controls.
// NIP-11 declares 31 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-31: alt summary for unknown kinds', () async {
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
        'kinds': [7777],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // Custom kind with unreadable content: alt is the
    // fallback a kind 1 client would show.
    final withAlt = Event.create(
      ana,
      kind: 7777,
      content: '{"jugada":"e4","tablero":"rnbqkbnr"}',
      tags: [
        ['alt', 'Partida de ajedrez: Ana jugó e4'],
      ],
      createdAt: now,
    );
    expect((await publish(cAna, withAlt))[2], isTrue);
    var m = await cReader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], withAlt.id);
    expect(
      m[2]['tags'],
      contains(equals(['alt', 'Partida de ajedrez: Ana jugó e4'])),
    );

    // Without alt gets in anyway: the relay does not require the summary.
    final withoutAlt = Event.create(
      beto,
      kind: 7777,
      content: '{"jugada":"e5"}',
      createdAt: now + 1,
    );
    expect((await publish(cBeto, withoutAlt))[2], isTrue);
    m = await cReader.next();
    expect(m[2]['id'], withoutAlt.id);

    // Long summary: "short" has no number in the spec.
    final length = Event.create(
      ana,
      kind: 7777,
      content: '{}',
      tags: [
        ['alt', 'Resumen ${'muy ' * 100}largo'],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cAna, length))[2], isTrue);
    m = await cReader.next();
    expect(m[2]['id'], length.id);
    cReader.send(['CLOSE', 'vivo']);
    print('live: with alt, without alt and long alt');

    // By REQ all three are served, with alt intact.
    final r = await reqUntilEose(cReader, 'q1', {
      'kinds': [7777],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      withAlt.id,
      withoutAlt.id,
      length.id,
    });
    final served = r.events.firstWhere((e) => e['id'] == withAlt.id);
    expect(
      served['tags'],
      contains(equals(['alt', 'Partida de ajedrez: Ana jugó e4'])),
    );

    // Invalid shape: neither gets in nor is stored.
    final invalid = <(String, List<List<String>>)>[
      (
        'alt duplicado',
        [
          ['alt', 'uno'],
          ['alt', 'dos'],
        ],
      ),
      (
        'alt sin valor',
        [
          ['alt'],
        ],
      ),
      (
        'tercer elemento',
        [
          ['alt', 'resumen', 'extra'],
        ],
      ),
      (
        'alt vacío',
        [
          ['alt', ''],
        ],
      ),
      (
        'alt solo espacios',
        [
          ['alt', '   '],
        ],
      ),
      (
        'alt con control',
        [
          ['alt', 'resumen\tcon tab'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, tags) = invalid[i];
      final ev = Event.create(
        ana,
        kind: 7777,
        content: '{}',
        tags: tags,
        createdAt: now + 10 + i,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-31'), reason: name);
    }

    final r2 = await reqUntilEose(cReader, 'q2', {
      'kinds': [7777],
    });
    expect(r2.events.map((e) => e['id']).toSet(), {
      withAlt.id,
      withoutAlt.id,
      length.id,
    });
    print('rejections without storing: ${invalid.length}');

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(31));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
