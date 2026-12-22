// NIP-56 kind 1984 reports test over WebSocket: note report
// (e with type + p), profile report (p with type + NIP-32 L/l) and
// blob report (x+e+server) live by `#p`/`#e`/`#x`; rejections without
// storing (without p, without type, made-up type, x without e, non-hex64
// p/e/x, non-URL server, l with undeclared namespace); the
// reported content stays served (no automatic moderation);
// NIP-11 declares 56.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-56: valid and invalid kind 1984 reports', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate(); // reported
    final beto = NostrKeys.generate(); // reports
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cMod = await rt.connect();

    final note = Event.create(
      ana,
      kind: 1,
      content: 'nota objetable',
      createdAt: now,
    );
    expect((await publish(cAna, note))[2], isTrue);

    // The moderator listens to reports about Ana live.
    cMod.send([
      'REQ',
      'reportes',
      {
        'kinds': [1984],
        '#p': [ana.publicKey],
      },
    ]);
    expect((await cMod.next())[0], 'EOSE');

    // 1) Note report: type in the e, p without type (spec example).
    final rNote = Event.create(
      beto,
      kind: 1984,
      content: 'insulta al rey',
      tags: [
        ['e', note.id, 'illegal'],
        ['p', ana.publicKey],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cBeto, rNote))[2], isTrue);
    var live = await cMod.next();
    expect(live[0], 'EVENT');
    expect(live[1], 'reportes');
    expect(live[2]['id'], rNote.id);
    print('live note report: ${live[2]['tags']}');

    // 2) Profile report with L/l (spec example).
    final rProfile = Event.create(
      beto,
      kind: 1984,
      content: '',
      tags: [
        ['p', ana.publicKey, 'impersonation'],
        ['L', 'social.nos.ontology'],
        ['l', 'NS-nud', 'social.nos.ontology'],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cBeto, rProfile))[2], isTrue);
    live = await cMod.next();
    expect(live[2]['id'], rProfile.id);
    print('live profile report: ${live[2]['tags']}');

    // 3) Blob report: x+e with type + server.
    final hash = 'a' * 64;
    final rBlob = Event.create(
      beto,
      kind: 1984,
      content: 'blob con malware',
      tags: [
        ['x', hash, 'malware'],
        ['e', note.id, 'malware'],
        ['p', ana.publicKey],
        ['server', 'https://media.example/blob.bin'],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cBeto, rBlob))[2], isTrue);
    live = await cMod.next();
    expect(live[2]['id'], rBlob.id);
    cMod.send(['CLOSE', 'reportes']);

    // Stored #e / #x / #l filters.
    var r = await reqUntilEose(cMod, 'q-e', {
      'kinds': [1984],
      '#e': [note.id],
    });
    expect(r.events.map((e) => e['id']), containsAll([rNote.id, rBlob.id]));
    expect(r.events, hasLength(2));
    r = await reqUntilEose(cMod, 'q-x', {
      'kinds': [1984],
      '#x': [hash],
    });
    expect(r.events.map((e) => e['id']), [rBlob.id]);
    r = await reqUntilEose(cMod, 'q-l', {
      'kinds': [1984],
      '#l': ['NS-nud'],
    });
    expect(r.events.map((e) => e['id']), [rProfile.id]);
    print('#e/#x/#l filters: OK');

    // No automatic moderation: the reported note stays served.
    r = await reqUntilEose(cMod, 'q-nota', {
      'ids': [note.id],
    });
    expect(r.events.map((e) => e['id']), [note.id]);

    // Rejections: OK false and not stored.
    final invalid = <(String, List<List<String>>)>[
      (
        'sin p',
        [
          ['e', note.id, 'spam'],
        ],
      ),
      (
        'sin tipo',
        [
          ['e', note.id],
          ['p', ana.publicKey],
        ],
      ),
      (
        'tipo inventado',
        [
          ['p', ana.publicKey, 'feo'],
        ],
      ),
      (
        'x sin e',
        [
          ['x', hash, 'malware'],
          ['p', ana.publicKey],
        ],
      ),
      (
        'p no hex64',
        [
          ['p', 'xyz', 'spam'],
        ],
      ),
      (
        'e no hex64',
        [
          ['e', 'xyz', 'spam'],
          ['p', ana.publicKey],
        ],
      ),
      (
        'x no hex64',
        [
          ['x', 'xyz', 'malware'],
          ['e', note.id],
          ['p', ana.publicKey],
        ],
      ),
      (
        'server no URL',
        [
          ['x', hash, 'malware'],
          ['e', note.id],
          ['p', ana.publicKey],
          ['server', 'media.example'],
        ],
      ),
      (
        'l namespace no declarado',
        [
          ['p', ana.publicKey, 'nudity'],
          ['l', 'NS-nud', 'otra.ontologia'],
        ],
      ),
    ];
    var t = now + 10;
    for (final (name, tags) in invalid) {
      final ev = Event.create(
        beto,
        kind: 1984,
        content: name,
        tags: tags,
        createdAt: t++,
      );
      final ok = await publish(cBeto, ev);
      print('rejection $name: $ok');
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-56'), reason: name);
    }
    r = await reqUntilEose(cMod, 'q-todos', {
      'kinds': [1984],
      'authors': [beto.publicKey],
    });
    expect(
      r.events,
      hasLength(3),
      reason: 'only the 3 valid reports were stored',
    );

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(56));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
