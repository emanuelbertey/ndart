// NIP-32 kind 1985 labels test over WebSocket: note label
// (L/l + e/p, spec license example), #t topic over
// pubkeys (permies example), r/a/t target and ugc without L, live
// by `#l`/`#L`; L/l self-report in kind 1 filtered by
// `#l`; rejections without storing (without l, without target, l without mark
// or undeclared mark with L present, non-hex64 e/p, a non-
// coordinate, r non-URL, empty t, empty L/l, self-report with
// foreign mark); NIP-11 declares 32 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-32: kind 1985 labels and L/l self-report', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate(); // labeled author
    final beto = NostrKeys.generate(); // labels
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();

    final note = Event.create(
      ana,
      kind: 1,
      content: 'nota a etiquetar',
      createdAt: now,
    );
    expect((await publish(cAna, note))[2], isTrue);

    // The reader listens to MIT labels live by #l.
    cReader.send([
      'REQ',
      'etiquetas',
      {
        'kinds': [1985],
        '#l': ['MIT'],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // 1) License over the note (spec example) + Ana p.
    final license = Event.create(
      beto,
      kind: 1985,
      content: 'licencia MIT',
      tags: [
        ['L', 'license'],
        ['l', 'MIT', 'license'],
        ['e', note.id, 'ws://127.0.0.1'],
        ['p', ana.publicKey, 'ws://127.0.0.1'],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cBeto, license))[2], isTrue);
    var live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[1], 'etiquetas');
    expect(live[2]['id'], license.id);
    print('live license label: ${live[2]['tags']}');
    cReader.send(['CLOSE', 'etiquetas']);

    // 2) #t topic over pubkeys (spec permies example).
    final topic = Event.create(
      beto,
      kind: 1985,
      content: '',
      tags: [
        ['L', '#t'],
        ['l', 'permies', '#t'],
        ['p', ana.publicKey],
        ['p', beto.publicKey],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cBeto, topic))[2], isTrue);

    // 3) r (URL), a (coordinate) and t (topic) targets in one 1985.
    final coord = '30023:${ana.publicKey}:mi-articulo';
    final several = Event.create(
      beto,
      kind: 1985,
      content: '',
      tags: [
        ['L', 'com.example.ontology'],
        ['l', 'VI-hum', 'com.example.ontology'],
        ['r', 'https://example.com/recurso'],
        ['a', coord],
        ['t', 'nostr'],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cBeto, several))[2], isTrue);

    // 4) Without L: implicit ugc, l without mark is accepted.
    final ugc = Event.create(
      beto,
      kind: 1985,
      content: '',
      tags: [
        ['l', 'favorito'],
        ['e', note.id],
      ],
      createdAt: now + 4,
    );
    expect((await publish(cBeto, ugc))[2], isTrue);

    // 5) Self-report: kind 1 with L/l (ISO-639-1 example).
    final auto = Event.create(
      ana,
      kind: 1,
      content: 'Beautiful day in Milan!',
      tags: [
        ['L', 'ISO-639-1'],
        ['l', 'en', 'ISO-639-1'],
      ],
      createdAt: now + 5,
    );
    expect((await publish(cAna, auto))[2], isTrue);

    // Stored #L / #l / #e / #a / #r / #t filters.
    Future<List<String>> ids(Map<String, dynamic> filter, String id) async {
      final r = await reqUntilEose(cReader, id, filter);
      return [for (final e in r.events) e['id'] as String];
    }

    expect(
      await ids({
        'kinds': [1985],
        '#L': ['license'],
      }, 'q-L'),
      [license.id],
    );
    expect(
      await ids({
        'kinds': [1985],
        '#l': ['permies'],
      }, 'q-l'),
      [topic.id],
    );
    expect(
      await ids({
        'kinds': [1985],
        '#e': [note.id],
      }, 'q-e'),
      containsAll([license.id, ugc.id]),
    );
    expect(
      await ids({
        'kinds': [1985],
        '#a': [coord],
      }, 'q-a'),
      [several.id],
    );
    expect(
      await ids({
        'kinds': [1985],
        '#r': ['https://example.com/recurso'],
      }, 'q-r'),
      [several.id],
    );
    expect(
      await ids({
        'kinds': [1985],
        '#t': ['nostr'],
      }, 'q-t'),
      [several.id],
    );
    expect(
      await ids({
        'kinds': [1],
        '#l': ['en'],
      }, 'q-auto'),
      [auto.id],
    );
    print('#L/#l/#e/#a/#r/#t filters + self-report: OK');

    // Rejections: OK false with NIP-32 and not stored.
    final invalid = <(String, int, List<List<String>>)>[
      (
        '1985 sin l',
        1985,
        [
          ['L', 'license'],
          ['e', note.id],
        ],
      ),
      (
        '1985 sin objetivo',
        1985,
        [
          ['L', 'license'],
          ['l', 'MIT', 'license'],
        ],
      ),
      (
        'l sin marca con L',
        1985,
        [
          ['L', 'license'],
          ['l', 'MIT'],
          ['e', note.id],
        ],
      ),
      (
        'marca no declarada',
        1985,
        [
          ['L', 'license'],
          ['l', 'MIT', 'otra'],
          ['e', note.id],
        ],
      ),
      (
        'e no hex64',
        1985,
        [
          ['l', 'x'],
          ['e', 'xyz'],
        ],
      ),
      (
        'p no hex64',
        1985,
        [
          ['l', 'x'],
          ['p', 'xyz'],
        ],
      ),
      (
        'a no coordenada',
        1985,
        [
          ['l', 'x'],
          ['a', 'no-es-coord'],
        ],
      ),
      (
        'r no URL',
        1985,
        [
          ['l', 'x'],
          ['r', 'example.com'],
        ],
      ),
      (
        't vacío',
        1985,
        [
          ['l', 'x'],
          ['t', ''],
        ],
      ),
      (
        'L vacío',
        1985,
        [
          ['L', ''],
          ['l', 'x'],
          ['e', note.id],
        ],
      ),
      (
        'l vacío',
        1985,
        [
          ['l', ''],
          ['e', note.id],
        ],
      ),
      (
        'auto-reporte marca ajena',
        1,
        [
          ['L', 'ISO-639-1'],
          ['l', 'en', 'ISO-3166-2'],
        ],
      ),
    ];
    var t = now + 10;
    for (final (name, kind, tags) in invalid) {
      final ev = Event.create(
        beto,
        kind: kind,
        content: name,
        tags: tags,
        createdAt: t++,
      );
      final ok = await publish(cBeto, ev);
      print('rejection $name: $ok');
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-32'), reason: name);
    }
    final r = await reqUntilEose(cReader, 'q-todos', {
      'kinds': [1985],
      'authors': [beto.publicKey],
    });
    expect(
      r.events,
      hasLength(4),
      reason: 'only the 4 valid labels were stored',
    );

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(32));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
