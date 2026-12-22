// NIP-08: legacy mentions `#[index]` (deprecated in favor of
// NIP-27). Client extraction/replacement: valid only if the
// index points to an `e`/`p` tag with hex64 value; out of
// range, other-type tag, leading zeros or huge index
// stay normal text, without replacement (spec). Creator: reuse
// equal tag without duplicating. Over WebSocket: note with `#[0]`/`#[1]`
// live and by `#p`/`#e`, and invalid mentions as free
// text the relay stores as is. NIP-11 declares 8.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/legacy_mentions.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  const pub =
      '27866e9d854c78ae625b867eefdfa9580434bc3e675be08d2acb526610d96fbe';
  const other =
      '79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798';

  test('extraction, replacement and creator', () {
    final tags = <List<String>>[
      ['p', pub],
      ['t', 'tema'],
      ['e', other],
    ];
    const text = 'hola #[0], mirá #[2] y otra vez #[0]';
    final mentions = extractLegacyMentions(text, tags);
    expect(mentions.map((m) => (m.tagIndex, m.type, m.value)), [
      (0, 'p', pub),
      (2, 'e', other),
      (0, 'p', pub),
    ]);
    expect(text.substring(mentions.first.start, mentions.first.end), '#[0]');
    expect(
      replaceLegacyMentions(text, tags, (m) => '@${m.value.substring(0, 4)}'),
      'hola @2786, mirá @79be y otra vez @2786',
    );

    // The invalid is not replaced: out of range, t tag, non-hex64
    // value, leading zeros, huge index, shapes that
    // are not the notation.
    final tagsBad = <List<String>>[
      ['p', 'no-es-hex'],
      ['t', 'tema'],
    ];
    for (final free in [
      'fuera #[9]',
      'tag t #[1]',
      'valor malo #[0]',
      'cero #[01]',
      'enorme #[999999999999]',
      'negativo #[-1]',
      'vacío #[]',
      'espacio #[ 0]',
      'sin cerrar #[0',
    ]) {
      expect(extractLegacyMentions(free, tagsBad), isEmpty, reason: free);
      expect(
        replaceLegacyMentions(free, tagsBad, (_) => '@x'),
        free,
        reason: free,
      );
    }
    // The #[1] over good tags is also a t tag: free text.
    expect(extractLegacyMentions('tema #[1]', tags), isEmpty);

    // Creator: appends at the end, reuses the equal one without duplicating and
    // does not mutate the received list.
    final fresh = legacyMention(tags, 'p', other);
    expect(fresh.text, '#[3]');
    expect(fresh.tags.last, ['p', other]);
    expect(tags, hasLength(3));
    final reused = legacyMention(tags, 'p', pub);
    expect(reused.text, '#[0]');
    expect(reused.tags, tags);
    expect(() => legacyMention(tags, 't', pub), throwsArgumentError);
    expect(() => legacyMention(tags, 'p', 'xyz'), throwsArgumentError);
  });

  test('NIP-08 over WebSocket: valid mention and free text', () async {
    final rt = await start();
    addTearDown(rt.close);
    final author = NostrKeys.generate();
    final mentioned = NostrKeys.generate();
    final reader = await rt.connect();
    final cAuthor = await rt.connect();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [1],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');

    // Quoted note first, to mention it with #[1] e.
    final quoted = Event.create(
      mentioned,
      kind: 1,
      content: 'nota citada',
      createdAt: now,
    );
    expect((await publish(cAuthor, quoted))[2], isTrue);
    expect((await reader.next())[2]['id'], quoted.id);

    var tags = <List<String>>[];
    final mPub = legacyMention(tags, 'p', mentioned.publicKey);
    tags = mPub.tags;
    final mEv = legacyMention(tags, 'e', quoted.id);
    tags = mEv.tags;
    final note = Event.create(
      author,
      kind: 1,
      content: 'hola ${mPub.text}, mirá ${mEv.text}',
      tags: tags,
      createdAt: now + 1,
    );
    expect(note.content, 'hola #[0], mirá #[1]');
    expect((await publish(cAuthor, note))[2], isTrue);
    final m = await reader.next();
    expect(m[2]['id'], note.id);
    expect(m[2]['content'], note.content);
    var r = await reqUntilEose(reader, 'por-p', {
      '#p': [mentioned.publicKey],
    });
    expect(r.events.map((e) => e['id']), [note.id]);
    r = await reqUntilEose(reader, 'por-e', {
      '#e': [quoted.id],
    });
    expect(r.events.map((e) => e['id']), [note.id]);

    // Invalid mentions: free text, they get in and are stored as
    // is; the relay does not reject for NIP-08.
    final free = Event.create(
      author,
      kind: 1,
      content: 'esto #[9] y #[0] no mencionan a nadie',
      tags: [
        ['t', 'tema'],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cAuthor, free))[2], isTrue);
    expect((await reader.next())[2]['content'], free.content);
    reader.send(['CLOSE', 'vivo']);

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(8));
  });
}
