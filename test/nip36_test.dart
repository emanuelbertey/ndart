// NIP-36 test over WebSocket: `content-warning` tag with
// optional reason in any kind (spec example note with
// NIP-32 `L`/`l`, note without reason, 30023 article),
// live and by REQ, filterable by the `#L`/`#l`
// label; note without warning gets in anyway (the relay hides
// nothing, that is the client's job). Rejections without storing: duplicate
// warning, third element, empty reason or only spaces.
// NIP-11 declares 36 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-36: content-warning with optional reason', () async {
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
        'kinds': [1, 30023],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // Spec example: note with t, L/l label
    // (content-warning namespace and another) and warning with reason.
    final example = Event.create(
      ana,
      kind: 1,
      content: 'contenido sensible #hastag\n',
      tags: [
        ['t', 'hastag'],
        ['L', 'content-warning'],
        ['l', 'reason', 'content-warning'],
        ['L', 'social.nos.ontology'],
        ['l', 'NS-nud', 'social.nos.ontology'],
        ['content-warning', 'motivo de prueba'],
      ],
      createdAt: now,
    );
    expect((await publish(cAna, example))[2], isTrue);
    var m = await cReader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], example.id);
    expect(
      m[2]['tags'],
      contains(equals(['content-warning', 'motivo de prueba'])),
    );

    // Without reason is also valid: the tag alone already warns.
    final withoutReason = Event.create(
      beto,
      kind: 1,
      content: 'esto se esconde hasta aprobar',
      tags: [
        ['content-warning'],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cBeto, withoutReason))[2], isTrue);
    m = await cReader.next();
    expect(m[2]['id'], withoutReason.id);

    // In another kind (30023 article) too: not only kind 1.
    final article = Event.create(
      ana,
      kind: 30023,
      content: 'artículo con aviso',
      tags: [
        ['d', 'con-aviso'],
        ['title', 'Con aviso'],
        ['content-warning', 'spoilers del final'],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cAna, article))[2], isTrue);
    m = await cReader.next();
    expect(m[2]['id'], article.id);
    cReader.send(['CLOSE', 'vivo']);
    print('live: spec example, without reason and 30023 article');

    // Without warning gets in anyway and is served anyway: hiding is the
    // client's job, the relay does not filter by content-warning.
    final common = Event.create(
      beto,
      kind: 1,
      content: 'nota común',
      createdAt: now + 3,
    );
    expect((await publish(cBeto, common))[2], isTrue);

    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [1, 30023],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      example.id,
      withoutReason.id,
      article.id,
      common.id,
    });

    // The L/l label is filtered (NIP-32): by namespace
    // and by value, only the spec example falls.
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [1],
      '#L': ['content-warning'],
    });
    expect(r.events.map((e) => e['id']), [example.id]);
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [1],
      '#l': ['reason'],
    });
    expect(r.events.map((e) => e['id']), [example.id]);
    print('REQ kinds 1/30023: 4; by #L/#l only the example');

    // Invalid shape: neither gets in nor is stored.
    final invalid = <(String, List<List<String>>)>[
      (
        'aviso duplicado',
        [
          ['content-warning', 'uno'],
          ['content-warning', 'dos'],
        ],
      ),
      (
        'aviso duplicado sin motivo',
        [
          ['content-warning'],
          ['content-warning'],
        ],
      ),
      (
        'tercer elemento',
        [
          ['content-warning', 'motivo', 'extra'],
        ],
      ),
      (
        'motivo vacío',
        [
          ['content-warning', ''],
        ],
      ),
      (
        'motivo solo espacios',
        [
          ['content-warning', '   '],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, tags) = invalid[i];
      final ev = Event.create(
        ana,
        kind: 1,
        content: 'aviso roto',
        tags: tags,
        createdAt: now + 10 + i,
      );
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-36'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [1, 30023],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      example.id,
      withoutReason.id,
      article.id,
      common.id,
    });
    print('only the 4 valid ones stored');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(36));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
