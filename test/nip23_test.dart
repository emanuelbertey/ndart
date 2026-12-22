// NIP-23 articles test over WebSocket: kind 30023 with d/title/
// summary/published_at/t, edit replacing by author+d,
// old version not clobbering, same d from another author coexists,
// draft 30024, REQ #d/#t/authors, live broadcast and rejections
// (without d, duplicate d, broken published_at, non-http image, empty t).
// NIP-11 declares 23.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-23: editable 30023 article and 30024 draft', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final reader = await rt.connect();

    reader.send([
      'REQ',
      'articulos',
      {
        'kinds': [30023],
        '#t': ['mate'],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');

    Event article(
      NostrKeys who,
      String content,
      int dt, {
      String d = 'mate-amargo',
      List<List<String>> extra = const [],
    }) => Event.create(
      who,
      kind: 30023,
      content: content,
      tags: [
        ['d', d],
        ['title', 'El mate amargo'],
        ['summary', 'Guía breve'],
        ['published_at', '$now'],
        ['t', 'mate'],
        ['t', 'uruguay'],
        ...extra,
      ],
      createdAt: now + dt,
    );

    final v1 = article(ana, '# Mate\n\nPrimera versión.', 0);
    expect((await publish(cAna, v1))[2], isTrue);
    final live = await reader.next();
    print('live #t=mate: ${live[2]['content']}');
    expect(live[2]['id'], v1.id);

    // Edit: same author + same d, newer, replaces.
    final v2 = article(ana, '# Mate\n\nSegunda versión corregida.', 10);
    expect((await publish(cAna, v2))[2], isTrue);
    expect((await reader.next())[2]['id'], v2.id);
    reader.send(['CLOSE', 'articulos']);

    // Old version of the same d: does not clobber the current one.
    final old = article(ana, '# Mate\n\nVersión vieja tardía.', 5);
    final okOld = await publish(cAna, old);
    print('old version: $okOld');
    expect(okOld[3], contains('duplicate'));

    // Same d, another author: coexists (coordinate includes pubkey).
    final fromBeto = article(beto, '# Mate de Beto', 11);
    expect((await publish(await rt.connect(), fromBeto))[2], isTrue);

    // Ana's 30024 draft with another d.
    final draft = Event.create(
      ana,
      kind: 30024,
      content: 'contenido-cifrado-por-el-cliente',
      tags: [
        ['d', 'borrador-mate'],
        ['title', 'Borrador'],
      ],
      createdAt: now + 12,
    );
    expect((await publish(cAna, draft))[2], isTrue);

    var r = await reqUntilEose(reader, 'q-d', {
      'kinds': [30023],
      '#d': ['mate-amargo'],
    });
    print(
      '#d=mate-amargo: '
      '${r.events.map((e) => e['content']).toList()}',
    );
    expect(r.events.map((e) => e['id']).toSet(), {
      v2.id,
      fromBeto.id,
    }, reason: 'only Ana last version and Beto one');
    final current = r.events.firstWhere((e) => e['id'] == v2.id);
    expect(current['tags'], contains(equals(['title', 'El mate amargo'])));
    expect(current['tags'], contains(equals(['published_at', '$now'])));

    r = await reqUntilEose(reader, 'q-autora', {
      'kinds': [30023],
      'authors': [ana.publicKey],
      '#t': ['uruguay'],
    });
    expect(r.events.map((e) => e['id']), [v2.id]);

    r = await reqUntilEose(reader, 'q-borrador', {
      'kinds': [30024],
      '#d': ['borrador-mate'],
    });
    expect(r.events.map((e) => e['id']), [draft.id]);

    final brokenOnes = <Event>[
      Event.create(ana, kind: 30023, content: '# Sin d', createdAt: now + 20),
      Event.create(
        ana,
        kind: 30023,
        content: '# Dos d',
        tags: [
          ['d', 'uno'],
          ['d', 'dos'],
        ],
        createdAt: now + 21,
      ),
      article(
        ana,
        '# Fecha rota',
        22,
        d: 'fecha',
        extra: [
          ['published_at', 'ayer'],
        ],
      ),
      article(
        ana,
        '# Imagen rota',
        23,
        d: 'imagen',
        extra: [
          ['image', 'ftp://ejemplo.test/x.png'],
        ],
      ),
      Event.create(
        ana,
        kind: 30023,
        content: '# Tema vacío',
        tags: [
          ['d', 'tema'],
          ['t', ''],
        ],
        createdAt: now + 24,
      ),
      Event.create(
        ana,
        kind: 30024,
        content: '   ',
        tags: [
          ['d', 'vacio'],
        ],
        createdAt: now + 25,
      ),
    ];
    // Duplicate published_at is also a rejection: the helper already sets one.
    for (final broken in brokenOnes) {
      final ok = await publish(cAna, broken);
      print('rejected kind ${broken.kind}: $ok');
      expect(ok[2], isFalse);
      expect(ok[3], contains('NIP-23'));
    }

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(23));
  });
}
