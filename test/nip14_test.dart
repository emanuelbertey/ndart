// NIP-14 test over WebSocket: kind 1 note with subject
// live, reply replicating the subject with `Re:` and `e` tag
// to the parent (NIP-10), subject over 80 characters
// (the spec recommends short, does not require it: gets in) and
// note without subject. Rejections without storing: two `subject`,
// without value, with extra element, empty, only spaces and
// with newline. The `subject` of another kind (NIP-34 patch)
// is untouched by this validator. NIP-11 declares 14
// (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-14: subject in text notes', () async {
    final rt = await start();
    addTearDown(rt.close);
    final author = NostrKeys.generate();
    final other = NostrKeys.generate();
    final reader = await rt.connect();
    final cAuthor = await rt.connect();
    final cOther = await rt.connect();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [1],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');

    final root = Event.create(
      author,
      kind: 1,
      content: 'Propongo juntarnos el sábado a revisar el relay.',
      tags: [
        ['subject', 'Juntada del sábado'],
      ],
      createdAt: now,
    );
    expect((await publish(cAuthor, root))[2], isTrue);
    var m = await reader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], root.id);
    expect(m[2]['tags'], [
      ['subject', 'Juntada del sábado'],
    ]);

    // Reply: the client replicates the decorated subject.
    final response = Event.create(
      other,
      kind: 1,
      content: 'Me sumo, llevo mate.',
      tags: [
        ['subject', 'Re: Juntada del sábado'],
        ['e', root.id, '', 'root'],
        ['p', author.publicKey],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cOther, response))[2], isTrue);
    m = await reader.next();
    expect(m[2]['id'], response.id);

    // Over 80 characters: short recommended, not required.
    final length = Event.create(
      author,
      kind: 1,
      content: 'Asunto largo pero válido.',
      tags: [
        ['subject', 'a' * 120],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cAuthor, length))[2], isTrue);
    expect((await reader.next())[2]['id'], length.id);

    final withoutSubject = Event.create(
      author,
      kind: 1,
      content: 'Nota común.',
      createdAt: now + 3,
    );
    expect((await publish(cAuthor, withoutSubject))[2], isTrue);
    expect((await reader.next())[2]['id'], withoutSubject.id);
    reader.send(['CLOSE', 'vivo']);

    final invalid = <(String, List<List<String>>)>[
      (
        'dos subject',
        [
          ['subject', 'uno'],
          ['subject', 'dos'],
        ],
      ),
      (
        'sin valor',
        [
          ['subject'],
        ],
      ),
      (
        'elemento de más',
        [
          ['subject', 'asunto', 'extra'],
        ],
      ),
      (
        'vacío',
        [
          ['subject', ''],
        ],
      ),
      (
        'solo espacios',
        [
          ['subject', '   '],
        ],
      ),
      (
        'salto de línea',
        [
          ['subject', 'primera\nsegunda'],
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, tags) = invalid[i];
      final ev = Event.create(
        author,
        kind: 1,
        content: 'no entra: $name',
        tags: tags,
        createdAt: now + 10 + i,
      );
      final ok = await publish(cAuthor, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-14'), reason: name);
    }

    final r = await reqUntilEose(reader, 'guardadas', {
      'kinds': [1],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      root.id,
      response.id,
      length.id,
      withoutSubject.id,
    });

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(14));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
