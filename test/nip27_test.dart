// NIP-27: `nostr:` references in text (spec example:
// `hello nostr:nprofile1…` with `p` tag), extraction with
// attached punctuation, suggested `p`/`q` tags without repeats,
// replacement for the reading client and what is not a reference
// (bare code without `nostr:`, tampered checksum, `nsec`, attached
// letter). Over WebSocket: note mentioning with tags live and
// by `#p`, `nevent` quote by `#q`, mention without tags (valid, does not
// notify), invalid mention as free text and 30023
// article with mention. NIP-11 declares 27 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip19.dart';
import 'package:ndart/nip21.dart';
import 'package:ndart/text_references.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  const pub =
      '3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d';
  const other =
      '79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798';

  test('spec example and extraction', () {
    // The referencia/nips/27.md example: mattn nprofile with
    // its p tag.
    const text =
        'hello '
        'nostr:nprofile1qqszclxx9f5haga8sfjjrulaxncvkfekj097t6f3pu65f86rvg49ehqj6f9dh';
    final refs = extractReferences(text);
    expect(refs, hasLength(1));
    expect(refs.single.entity.type, 'nprofile');
    expect(
      refs.single.entity.special,
      '2c7cc62a697ea3a7826521f3fd34f0cb273693cbe5e9310f35449f43622a5cdc',
    );
    expect(text.substring(refs.single.start, refs.single.end), refs.single.uri);
    expect(tagsForReferences(text), [
      ['p', refs.single.entity.special],
    ]);

    // Attached punctuation and parentheses do not enter the URI; two
    // mentions of the same profile do not duplicate the tag.
    final withPoints = 'hola (${uriNpub(pub)}), y otra vez ${uriNpub(pub)}.';
    expect(extractReferences(withPoints), hasLength(2));
    expect(tagsForReferences(withPoints), [
      ['p', pub],
    ]);
    expect(
      replaceReferences(
        withPoints,
        (r) => '@${r.entity.special.substring(0, 4)}',
      ),
      'hola (@3bf0), y otra vez @3bf0.',
    );

    // Quotes: bare note, nevent with relay+author, naddr as
    // q coordinate, nrelay without tag.
    final quote =
        'mirá ${uriNote(other)} y '
        '${uriNevent(pub, relays: ['wss://r.x.com'], authorHex: other, kind: 1)} '
        'y ${uriNaddr('mi-articulo', pub, 30023)} y '
        '${uriNostr(encodeNrelay('wss://r.x.com'))}';
    expect(extractReferences(quote).map((r) => r.entity.type), [
      'note',
      'nevent',
      'naddr',
      'nrelay',
    ]);
    expect(tagsForReferences(quote), [
      ['q', other],
      ['q', pub, 'wss://r.x.com', other],
      ['q', '30023:$pub:mi-articulo'],
    ]);
  });

  test('what is not a reference stays free text', () {
    const nsec =
        'nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5';
    for (final text in [
      'sin menciones',
      'código pelado ${encodeNpub(pub)} sin prefijo',
      'checksum tocado ${uriNpub(pub)}q',
      'privada nostr:$nsec nunca',
      'pegado x${uriNpub(pub)}',
      'nostr:npub1ejemplo',
      'nostr:',
    ]) {
      expect(extractReferences(text), isEmpty, reason: text);
      expect(tagsForReferences(text), isEmpty, reason: text);
      expect(replaceReferences(text, (_) => '@x'), text, reason: text);
    }
  });

  test('NIP-27 over WebSocket: mention, quote and free text', () async {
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

    // Mention with suggested tags: live and by #p.
    final textMention = 'hola ${uriNprofile(mentioned.publicKey)} !';
    final mention = Event.create(
      author,
      kind: 1,
      content: textMention,
      tags: tagsForReferences(textMention),
      createdAt: now,
    );
    expect((await publish(cAuthor, mention))[2], isTrue);
    var m = await reader.next();
    expect(m[2]['id'], mention.id);
    expect(m[2]['tags'], [
      ['p', mentioned.publicKey],
    ]);
    var r = await reqUntilEose(reader, 'por-p', {
      '#p': [mentioned.publicKey],
    });
    expect(r.events.map((e) => e['id']), [mention.id]);

    // Quote to the previous note with q: served by #q.
    final textQuote =
        'esto ${uriNevent(mention.id, authorHex: author.publicKey, kind: 1)}';
    final quote = Event.create(
      mentioned,
      kind: 1,
      content: textQuote,
      tags: tagsForReferences(textQuote),
      createdAt: now + 1,
    );
    expect((await publish(cAuthor, quote))[2], isTrue);
    expect((await reader.next())[2]['id'], quote.id);
    r = await reqUntilEose(reader, 'por-q', {
      '#q': [mention.id],
    });
    expect(r.events.map((e) => e['id']), [quote.id]);

    // Mention without tags: still valid, but does not notify (#p does not
    // bring it) — the spec leaves it to the client.
    final withoutTags = Event.create(
      author,
      kind: 1,
      content: 'sin avisar ${uriNpub(mentioned.publicKey)}',
      createdAt: now + 2,
    );
    expect((await publish(cAuthor, withoutTags))[2], isTrue);
    expect((await reader.next())[2]['id'], withoutTags.id);
    r = await reqUntilEose(reader, 'por-p-2', {
      '#p': [mentioned.publicKey],
    });
    expect(r.events.map((e) => e['id']), [mention.id]);

    // Invalid mention: free text, gets in and is stored as is.
    final invalid = Event.create(
      author,
      kind: 1,
      content: 'esto nostr:npub1ejemplo no es mención',
      createdAt: now + 3,
    );
    expect((await publish(cAuthor, invalid))[2], isTrue);
    m = await reader.next();
    expect(m[2]['content'], invalid.content);
    reader.send(['CLOSE', 'vivo']);

    // Also in a 30023 article (readable content, spec).
    final textArticle = 'gracias ${uriNpub(mentioned.publicKey)}';
    final article = Event.create(
      author,
      kind: 30023,
      content: textArticle,
      tags: [
        ['d', 'con-mencion'],
        ...tagsForReferences(textArticle),
      ],
      createdAt: now + 4,
    );
    expect((await publish(cAuthor, article))[2], isTrue);
    r = await reqUntilEose(reader, 'articulo', {
      'kinds': [30023],
      '#p': [mentioned.publicKey],
    });
    expect(r.events.map((e) => e['id']), [article.id]);

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(27));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
