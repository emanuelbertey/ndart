// NIP-33 test over WebSocket: addressable events
// (kind 30000-39999, today text in NIP-01) identified by the
// kind:pubkey:d coordinate. Only the newest version of
// each coordinate remains: another `d`, another author or another kind coexist;
// an old version arriving late neither clobbers nor is broadcast; on
// created_at tie the smaller id wins. Without `d` and with empty `d`
// they share a coordinate, and with several `d` the first
// wins. `#d`/`#a` filters, range edges (30000 and 39999
// addressable, 40000 regular) and NIP-09 coordinate deletion
// with tombstone. NIP-11 declares 33 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-33: addressables by kind:pubkey:d coordinate', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();

    Event addressable(
      NostrKeys who,
      String content, {
      int kind = 32123,
      List<List<String>> tags = const [
        ['d', 'cosa'],
      ],
      required int created,
    }) => Event.create(
      who,
      kind: kind,
      content: content,
      tags: tags,
      createdAt: created,
    );

    cReader.send([
      'REQ',
      'vivo',
      {
        'kinds': [32123],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // v1 and v2 of the same coordinate: v2 replaces v1.
    final v1 = addressable(ana, 'v1', created: now);
    expect((await publish(cAna, v1))[2], isTrue);
    expect((await cReader.next())[2]['id'], v1.id);
    final v2 = addressable(ana, 'v2', created: now + 10);
    expect((await publish(cAna, v2))[2], isTrue);
    expect((await cReader.next())[2]['id'], v2.id);

    // An old one arriving late: OK duplicate, neither stored nor
    // broadcast (the reader first receives the later marker).
    final old = addressable(ana, 'vieja', created: now + 5);
    final okOld = await publish(cAna, old);
    expect(okOld[2], isTrue);
    expect(okOld[3], contains('duplicate'));
    final mark = addressable(
      ana,
      'marca',
      tags: [
        ['d', 'marca'],
      ],
      created: now + 11,
    );
    expect((await publish(cAna, mark))[2], isTrue);
    expect(
      (await cReader.next())[2]['id'],
      mark.id,
      reason: 'the old one was not broadcast live',
    );

    // Another d, another author with the same d and another kind with the
    // same d: distinct coordinates, coexist with v2.
    final otherD = addressable(
      ana,
      'otra',
      tags: [
        ['d', 'otra'],
      ],
      created: now + 12,
    );
    final fromBeto = addressable(beto, 'de beto', created: now + 13);
    final otherKind = addressable(
      ana,
      'otro kind',
      kind: 32124,
      created: now + 14,
    );
    expect((await publish(cAna, otherD))[2], isTrue);
    expect((await publish(cBeto, fromBeto))[2], isTrue);
    expect((await publish(cAna, otherKind))[2], isTrue);
    for (final e in [otherD, fromBeto]) {
      expect((await cReader.next())[2]['id'], e.id);
    }
    cReader.send(['CLOSE', 'vivo']);

    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [32123],
      'authors': [ana.publicKey],
      '#d': ['cosa'],
    });
    expect(r.events.map((e) => e['id']), [
      v2.id,
    ], reason: 'by #d only the last version remains');
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [32123, 32124],
      '#d': ['cosa'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      v2.id,
      fromBeto.id,
      otherKind.id,
    });

    // created_at tie: the smaller id wins, whichever order
    // it arrives in.
    final candidates = [
      for (var i = 0; i < 4; i++)
        addressable(
          ana,
          'empate $i',
          tags: [
            ['d', 'empate'],
          ],
          created: now + 20,
        ),
    ]..sort((a, b) => a.id.compareTo(b.id));
    final smaller = candidates.first;
    final larger = candidates.last;
    expect((await publish(cAna, larger))[2], isTrue);
    expect(
      (await publish(cAna, smaller))[2],
      isTrue,
      reason: 'the smaller id replaces on tie',
    );
    final okLarger = await publish(cAna, candidates[1]);
    expect(
      okLarger[3],
      contains('duplicate'),
      reason: 'a larger id on tie does not clobber the smaller',
    );
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [32123],
      '#d': ['empate'],
    });
    expect(r.events.map((e) => e['id']), [smaller.id]);

    // Without d and with empty d: same coordinate (d = '').
    final withoutD = addressable(ana, 'sin d', tags: [], created: now + 30);
    final dEmpty = addressable(
      ana,
      'd vacío',
      tags: [
        ['d', ''],
      ],
      created: now + 31,
    );
    expect((await publish(cAna, withoutD))[2], isTrue);
    expect((await publish(cAna, dEmpty))[2], isTrue);
    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [32123],
      'authors': [ana.publicKey],
    });
    final idsAna = r.events.map((e) => e['id']).toSet();
    expect(idsAna, contains(dEmpty.id));
    expect(idsAna, isNot(contains(withoutD.id)));

    // Several d: the coordinate is the first. An event with
    // d=second only coexists; a new one with d=first replaces
    // the several-d one without touching the d=second one.
    final severalD = addressable(
      ana,
      'varios',
      tags: [
        ['d', 'primero'],
        ['d', 'segundo'],
      ],
      created: now + 40,
    );
    final onlySecond = addressable(
      ana,
      'segundo solo',
      tags: [
        ['d', 'segundo'],
      ],
      created: now + 41,
    );
    final freshFirst = addressable(
      ana,
      'primero nuevo',
      tags: [
        ['d', 'primero'],
      ],
      created: now + 42,
    );
    expect((await publish(cAna, severalD))[2], isTrue);
    expect((await publish(cAna, onlySecond))[2], isTrue);
    expect((await publish(cAna, freshFirst))[2], isTrue);
    r = await reqUntilEose(cReader, 'q5', {
      'kinds': [32123],
      'authors': [ana.publicKey],
      '#d': ['primero', 'segundo'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      freshFirst.id,
      onlySecond.id,
    });

    // Coordinate reference: note with a tag to 32123:...:cosa,
    // filterable by #a.
    final coordinate = '32123:${ana.publicKey}:cosa';
    final quote = Event.create(
      beto,
      kind: 1,
      content: 'miren esto',
      tags: [
        ['a', coordinate],
      ],
      createdAt: now + 50,
    );
    expect((await publish(cBeto, quote))[2], isTrue);
    r = await reqUntilEose(cReader, 'q6', {
      'kinds': [1],
      '#a': [coordinate],
    });
    expect(r.events.map((e) => e['id']), [quote.id]);

    // Range edges: 30000 (NIP-51 follow set) and 39999
    // replace by coordinate; 40000 is regular and stores
    // every version.
    for (final kind in [30000, 39999]) {
      final tags = kind == 30000
          ? [
              ['d', 'borde'],
              ['p', beto.publicKey],
            ]
          : [
              ['d', 'borde'],
            ];
      final a = addressable(
        ana,
        'borde v1 $kind',
        kind: kind,
        tags: tags,
        created: now + 60,
      );
      final b = addressable(
        ana,
        'borde v2 $kind',
        kind: kind,
        tags: tags,
        created: now + 61,
      );
      expect((await publish(cAna, a))[2], isTrue);
      expect((await publish(cAna, b))[2], isTrue);
      r = await reqUntilEose(cReader, 'q$kind', {
        'kinds': [kind],
        '#d': ['borde'],
      });
      expect(r.events.map((e) => e['id']), [b.id], reason: 'kind $kind');
    }
    final regular1 = addressable(
      ana,
      'regular v1',
      kind: 40000,
      created: now + 62,
    );
    final regular2 = addressable(
      ana,
      'regular v2',
      kind: 40000,
      created: now + 63,
    );
    expect((await publish(cAna, regular1))[2], isTrue);
    expect((await publish(cAna, regular2))[2], isTrue);
    r = await reqUntilEose(cReader, 'q7', {
      'kinds': [40000],
      '#d': ['cosa'],
    });
    expect(r.events.map((e) => e['id']).toSet(), {regular1.id, regular2.id});

    // Coordinate deletion (NIP-09): kind 5 with a tag deletes
    // the current version and leaves a tombstone; re-publishing something no newer
    // than the deletion does not resurrect, a newer one does get in.
    final deleted = Event.create(
      ana,
      kind: 5,
      content: 'fuera',
      tags: [
        ['a', coordinate],
        ['k', '32123'],
      ],
      createdAt: now + 70,
    );
    expect((await publish(cAna, deleted))[2], isTrue);
    r = await reqUntilEose(cReader, 'q8', {
      'kinds': [32123],
      'authors': [ana.publicKey],
      '#d': ['cosa'],
    });
    expect(r.events, isEmpty);
    final resurrectsOld = addressable(ana, 'zombie', created: now + 65);
    final okZombie = await publish(cAna, resurrectsOld);
    expect(okZombie[2], isFalse);
    expect(okZombie[3], contains('borrado'));
    final reborn = addressable(ana, 'renacida', created: now + 71);
    expect((await publish(cAna, reborn))[2], isTrue);
    r = await reqUntilEose(cReader, 'q9', {
      'kinds': [32123],
      'authors': [ana.publicKey],
      '#d': ['cosa'],
    });
    expect(r.events.map((e) => e['id']), [reborn.id]);

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(33));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
