// NIP-75 zap goals test over WebSocket: Ana publishes
// a complete kind 9041 from the spec example (relays,
// amount, closed_at, image, summary, r, a to an article and
// beneficiaries in NIP-57 zap tags; arrives live), Beto
// a minimal one and a 30023 article linking it with `goal`
// tag; queried by kind/author. Rejections without storing:
// without description, absent/duplicate/zero/decimal amount/
// with extra elements, absent/empty/duplicate/http/
// repeated relays, broken/duplicate closed_at, broken/
// duplicate image, empty/duplicate summary, broken/repeated r,
// non-addressable/broken/repeated a, and broken/
// repeated goal tag in an article; NIP-11 declares 75 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-75: complete goal, minimal, goal in article', () async {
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
      'objetivos',
      {
        'kinds': [9041],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    final complete = Event.create(
      ana,
      kind: 9041,
      content: 'Gastos de viaje a Nostrasia',
      tags: [
        [
          'relays',
          'wss://alicerelay.example.com',
          'wss://bobrelay.example.com',
        ],
        ['amount', '210000'],
        ['closed_at', '${now + 86400}'],
        ['image', 'https://example.com/viaje.jpg'],
        ['summary', 'Pasaje y estadía'],
        ['r', 'https://example.com/campana'],
        ['a', '30023:${ana.publicKey}:viaje', 'wss://relay.example.com'],
        ['zap', ana.publicKey, 'wss://alicerelay.example.com', '2'],
        ['zap', beto.publicKey, 'wss://bobrelay.example.com', '1'],
      ],
      createdAt: now,
    );
    expect((await publish(cAna, complete))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], complete.id);
    print('live goal 9041: ${live[2]['content']}');
    cReader.send(['CLOSE', 'objetivos']);

    // Spec minimum: only amount + relays.
    final minimum = Event.create(
      beto,
      kind: 9041,
      content: 'Meta mínima',
      tags: [
        ['relays', 'wss://relay.example.com'],
        ['amount', '1000'],
      ],
      createdAt: now + 10,
    );
    expect((await publish(cBeto, minimum))[2], isTrue);

    // An addressable links the goal with goal tag.
    final article = Event.create(
      ana,
      kind: 30023,
      content: '# Viaje\n\nAyudanos a llegar.',
      tags: [
        ['d', 'viaje'],
        ['title', 'Viaje'],
        ['goal', complete.id, 'wss://alicerelay.example.com'],
      ],
      createdAt: now + 20,
    );
    expect((await publish(cAna, article))[2], isTrue);

    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [9041],
    });
    expect(r.events.map((e) => e['id']).toSet(), {complete.id, minimum.id});
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [9041],
      'authors': [ana.publicKey],
    });
    expect(r.events.map((e) => e['id']).toSet(), {complete.id});
    print('kind/author filters and article with goal: OK');

    // Rejections: invalid shape is not stored.
    List<List<String>> base() => [
      ['relays', 'wss://relay.example.com'],
      ['amount', '210000'],
    ];
    List<List<String>> withoutTag(String name) => [
      for (final t in base())
        if (t[0] != name) t,
    ];
    List<List<String>> withTag(List<String> tag) => [...base(), tag];
    List<List<String>> replacing(String name, List<String> tag) => [
      for (final t in base())
        if (t[0] == name) tag else t,
    ];

    final invalid = <(String, String, List<List<String>>)>[
      ('without description', '  ', base()),
      ('without amount', 'meta', withoutTag('amount')),
      ('amount duplicado', 'meta', withTag(['amount', '1000'])),
      ('amount cero', 'meta', replacing('amount', ['amount', '0'])),
      ('amount decimal', 'meta', replacing('amount', ['amount', '2.5'])),
      (
        'amount con elementos de más',
        'meta',
        replacing('amount', ['amount', '210000', 'sats']),
      ),
      ('without relays', 'meta', withoutTag('relays')),
      ('relays empty', 'meta', replacing('relays', ['relays'])),
      (
        'relays duplicado',
        'meta',
        withTag(['relays', 'wss://otro.example.com']),
      ),
      (
        'relays http',
        'meta',
        replacing('relays', ['relays', 'https://relay.example.com']),
      ),
      (
        'relays repetido',
        'meta',
        replacing('relays', [
          'relays',
          'wss://relay.example.com',
          'wss://relay.example.com',
        ]),
      ),
      ('closed_at broken', 'meta', withTag(['closed_at', 'mañana'])),
      (
        'closed_at duplicado',
        'meta',
        [
          ...withTag(['closed_at', '${now + 100}']),
          ['closed_at', '${now + 200}'],
        ],
      ),
      ('image broken', 'meta', withTag(['image', 'ftp://example.com/x.jpg'])),
      (
        'image duplicada',
        'meta',
        [
          ...withTag(['image', 'https://example.com/a.jpg']),
          ['image', 'https://example.com/b.jpg'],
        ],
      ),
      ('summary empty', 'meta', withTag(['summary', '  '])),
      (
        'summary duplicado',
        'meta',
        [
          ...withTag(['summary', 'a']),
          ['summary', 'b'],
        ],
      ),
      ('r broken', 'meta', withTag(['r', 'no-es-url'])),
      (
        'r repetido',
        'meta',
        [
          ...withTag(['r', 'https://example.com/campana']),
          ['r', 'https://example.com/campana'],
        ],
      ),
      ('a not addressable', 'meta', withTag(['a', '1:${ana.publicKey}:x'])),
      ('a broken', 'meta', withTag(['a', 'sin-coordenada'])),
      (
        'a repetido',
        'meta',
        [
          ...withTag(['a', '30023:${ana.publicKey}:viaje']),
          ['a', '30023:${ana.publicKey}:viaje'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, content, tags) = invalid[i];
      final ev = Event.create(
        ana,
        kind: 9041,
        content: content,
        tags: tags,
        createdAt: now + 100 + i,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-75'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    // Broken/repeated goal tag in an addressable does not pass either.
    final goalsBrokenOnes = <(String, List<List<String>>)>[
      (
        'goal id roto',
        [
          ['d', 'roto1'],
          ['title', 'Roto'],
          ['goal', 'xyz'],
        ],
      ),
      (
        'goal hint roto',
        [
          ['d', 'roto2'],
          ['title', 'Roto'],
          ['goal', complete.id, 'https://relay.example.com'],
        ],
      ),
      (
        'goal repetido',
        [
          ['d', 'roto3'],
          ['title', 'Roto'],
          ['goal', complete.id],
          ['goal', complete.id],
        ],
      ),
    ];
    for (var i = 0; i < goalsBrokenOnes.length; i++) {
      final (name, tags) = goalsBrokenOnes[i];
      final ev = Event.create(
        ana,
        kind: 30023,
        content: 'texto',
        tags: tags,
        createdAt: now + 200 + i,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-75'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [9041],
    });
    expect(r.events.map((e) => e['id']).toSet(), {complete.id, minimum.id});
    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [30023],
    });
    expect(r.events.map((e) => e['id']).toSet(), {article.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(75));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
