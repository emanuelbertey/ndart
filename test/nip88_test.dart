// NIP-88 polls test over WebSocket: Ana publishes 1068
// singlechoice poll with relay/endsAt (arrives live), Beto and
// Caro answer 1018 and are queried by `#e`; multiplechoice
// poll with two-option answer; poll without
// polltype (counts as singlechoice); rejections without storing (without
// question, a single option, broken/repeated option, non-ws
// relay, broken/duplicate polltype, broken/past endsAt, answer
// without e/with two e/broken e/non-ws hint/without response/broken
// response); NIP-11 declares 88 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-88: poll 1068 and answers 1018', () async {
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
      'encuestas',
      {
        'kinds': [1068],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // 1) Singlechoice poll (spec example).
    final poll = Event.create(
      ana,
      kind: 1068,
      content: 'Pineapple on pizza',
      tags: [
        ['option', 'qj518h583', 'Yay'],
        ['option', 'gga6cdnqj', 'Nay'],
        ['relay', rt.url],
        ['polltype', 'singlechoice'],
        ['endsAt', '${now + 3600}'],
      ],
      createdAt: now,
    );
    expect((await publish(cAna, poll))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], poll.id);
    print('live poll: ${live[2]['content']}');
    cReader.send(['CLOSE', 'encuestas']);

    // 2) Beto and Caro answers; query by #e.
    final voteBeto = Event.create(
      beto,
      kind: 1018,
      content: '',
      tags: [
        ['e', poll.id, rt.url],
        ['response', 'qj518h583'],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cBeto, voteBeto))[2], isTrue);
    final voteCaro = Event.create(
      caro,
      kind: 1018,
      content: '',
      tags: [
        ['e', poll.id],
        ['response', 'gga6cdnqj'],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cCaro, voteCaro))[2], isTrue);
    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [1018],
      '#e': [poll.id],
    });
    expect(r.events.map((e) => e['id']).toSet(), {voteBeto.id, voteCaro.id});
    print('answers by #e: ${r.events.length}');

    // 3) Multiplechoice: an answer with two options.
    final multi = Event.create(
      ana,
      kind: 1068,
      content: '¿Qué toppings?',
      tags: [
        ['option', 'a1', 'Jamón'],
        ['option', 'b2', 'Queso'],
        ['option', 'c3', 'Ananá'],
        ['polltype', 'multiplechoice'],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cAna, multi))[2], isTrue);
    final voteMulti = Event.create(
      beto,
      kind: 1018,
      content: '',
      tags: [
        ['e', multi.id],
        ['response', 'a1'],
        ['response', 'c3'],
      ],
      createdAt: now + 4,
    );
    expect((await publish(cBeto, voteMulti))[2], isTrue);

    // 4) Without polltype: counts as singlechoice, accepted anyway.
    final withoutType = Event.create(
      ana,
      kind: 1068,
      content: '¿Mate amargo?',
      tags: [
        ['option', 'si', 'Sí'],
        ['option', 'no', 'No'],
      ],
      createdAt: now + 5,
    );
    expect((await publish(cAna, withoutType))[2], isTrue);
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [1068],
      'authors': [ana.publicKey],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      poll.id,
      multi.id,
      withoutType.id,
    });
    print('stored polls: ${r.events.length}');

    // Rejections: none is stored.
    final invalid = <(String, int, String, List<List<String>>)>[
      (
        'sin pregunta',
        1068,
        '',
        [
          ['option', 'a1', 'A'],
          ['option', 'b2', 'B'],
        ],
      ),
      (
        'una sola opción',
        1068,
        '¿?',
        [
          ['option', 'a1', 'A'],
        ],
      ),
      (
        'opción sin etiqueta',
        1068,
        '¿?',
        [
          ['option', 'a1'],
          ['option', 'b2', 'B'],
        ],
      ),
      (
        'id de opción no alfanumérico',
        1068,
        '¿?',
        [
          ['option', 'a-1', 'A'],
          ['option', 'b2', 'B'],
        ],
      ),
      (
        'id de opción repetido',
        1068,
        '¿?',
        [
          ['option', 'a1', 'A'],
          ['option', 'a1', 'Otra'],
        ],
      ),
      (
        'relay no ws',
        1068,
        '¿?',
        [
          ['option', 'a1', 'A'],
          ['option', 'b2', 'B'],
          ['relay', 'https://example.com'],
        ],
      ),
      (
        'polltype roto',
        1068,
        '¿?',
        [
          ['option', 'a1', 'A'],
          ['option', 'b2', 'B'],
          ['polltype', 'ranked'],
        ],
      ),
      (
        'polltype duplicado',
        1068,
        '¿?',
        [
          ['option', 'a1', 'A'],
          ['option', 'b2', 'B'],
          ['polltype', 'singlechoice'],
          ['polltype', 'multiplechoice'],
        ],
      ),
      (
        'endsAt no numérico',
        1068,
        '¿?',
        [
          ['option', 'a1', 'A'],
          ['option', 'b2', 'B'],
          ['endsAt', 'mañana'],
        ],
      ),
      (
        'endsAt ya pasado',
        1068,
        '¿?',
        [
          ['option', 'a1', 'A'],
          ['option', 'b2', 'B'],
          ['endsAt', '$now'],
        ],
      ),
      (
        'respuesta sin e',
        1018,
        '',
        [
          ['response', 'a1'],
        ],
      ),
      (
        'respuesta con dos e',
        1018,
        '',
        [
          ['e', poll.id],
          ['e', multi.id],
          ['response', 'a1'],
        ],
      ),
      (
        'respuesta e roto',
        1018,
        '',
        [
          ['e', 'xyz'],
          ['response', 'a1'],
        ],
      ),
      (
        'respuesta hint no ws',
        1018,
        '',
        [
          ['e', poll.id, 'https://example.com'],
          ['response', 'a1'],
        ],
      ),
      (
        'respuesta sin response',
        1018,
        '',
        [
          ['e', poll.id],
        ],
      ),
      (
        'response roto',
        1018,
        '',
        [
          ['e', poll.id],
          ['response', 'a-1'],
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
      expect(ok[3], contains('NIP-88'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    // The valid stuff stays intact after the rejections.
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [1068, 1018],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      poll.id,
      multi.id,
      withoutType.id,
      voteBeto.id,
      voteCaro.id,
      voteMulti.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(88));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
