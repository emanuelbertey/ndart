// NIP-85 test over WebSocket: trust assertions
// 30382 (user, rank/followers/free `t` topics + `p`
// hint), 30383 (event), 30384 (addressable) and 30385
// (NIP-73 identifier with its `k`), replacement by
// provider+kind+`d`, `#d`/`#p`/`#k` filters, and public
// 10040 providers (two for the same result) and private
// NIP-44 encrypted. Rejections without storing: without `d`/malformed
// subject, rank outside 0-100, result from another kind,
// duplicate, without result, foreign or http `p` hint, 30385
// without `k` or with non-matching `k`, 10040 with bad kind/tag,
// bad pubkey/relay, duplicate or plaintext list.
// NIP-11 declares 85 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-85: assertions 30382-30385 and providers 10040', () async {
    final rt = await start();
    addTearDown(rt.close);
    final provider = NostrKeys.generate();
    final otherProvider = NostrKeys.generate();
    final ana = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cProv = await rt.connect();
    final cAna = await rt.connect();
    final cReader = await rt.connect();

    cReader.send([
      'REQ',
      'vivo',
      {
        'kinds': [30382, 30383, 30384, 30385, 10040],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // 30382: spec example (rank 89) + followers, active
    // hours, common t topics as free string (not NIP-24
    // hashtag) and p hint to the user relay.
    final envelopeAna = Event.create(
      provider,
      kind: 30382,
      content: '',
      tags: [
        ['d', ana.publicKey],
        ['p', ana.publicKey, 'wss://relay.example.com'],
        ['rank', '89'],
        ['followers', '1234'],
        ['active_hours_start', '9'],
        ['active_hours_end', '24'],
        ['t', 'Bitcoin'],
        ['t', 'open source'],
      ],
      createdAt: now,
    );
    expect((await publish(cProv, envelopeAna))[2], isTrue);
    var m = await cReader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], envelopeAna.id);

    // Replacement: same provider+kind+d, new rank; the
    // old one stops being served.
    final envelopeAnaV2 = Event.create(
      provider,
      kind: 30382,
      content: '',
      tags: [
        ['d', ana.publicKey],
        ['rank', '91'],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cProv, envelopeAnaV2))[2], isTrue);
    expect((await cReader.next())[2]['id'], envelopeAnaV2.id);

    // 30383 over a note, 30384 over an addressable
    // article, 30385 over an ISBN (NIP-73).
    final note = Event.create(
      ana,
      kind: 1,
      content: 'nota calificada',
      createdAt: now + 2,
    );
    expect((await publish(cAna, note))[2], isTrue);
    final envelopeNote = Event.create(
      provider,
      kind: 30383,
      content: '',
      tags: [
        ['d', note.id],
        ['e', note.id],
        ['rank', '70'],
        ['comment_cnt', '3'],
        ['zap_amount', '2100'],
      ],
      createdAt: now + 3,
    );
    final coordinate = '30023:${ana.publicKey}:mi-articulo';
    final envelopeArticle = Event.create(
      provider,
      kind: 30384,
      content: '',
      tags: [
        ['d', coordinate],
        ['a', coordinate, 'wss://relay.example.com'],
        ['rank', '55'],
        ['reaction_cnt', '8'],
      ],
      createdAt: now + 4,
    );
    final envelopeBook = Event.create(
      provider,
      kind: 30385,
      content: '',
      tags: [
        ['d', 'isbn:9783161484100'],
        ['k', 'isbn'],
        ['rank', '80'],
        ['comment_cnt', '2'],
      ],
      createdAt: now + 5,
    );
    for (final ev in [envelopeNote, envelopeArticle, envelopeBook]) {
      expect((await publish(cProv, ev))[2], isTrue, reason: '${ev.kind}');
      expect((await cReader.next())[2]['id'], ev.id);
    }
    cReader.send(['CLOSE', 'vivo']);
    print('live: 30382 x2 (replacement), 30383, 30384, 30385');

    // Public 10040: two providers for 30382:rank (as in
    // the spec example) and one for zap_amt_sent.
    final providers = Event.create(
      ana,
      kind: 10040,
      content: '',
      tags: [
        ['30382:rank', provider.publicKey, 'wss://nip85.example.com'],
        ['30382:rank', otherProvider.publicKey, 'wss://otro.example.com'],
        ['30382:zap_amt_sent', provider.publicKey, 'wss://nip85.example.com'],
        ['30385:rank', provider.publicKey, 'wss://nip85.example.com'],
      ],
      createdAt: now + 6,
    );
    expect((await publish(cAna, providers))[2], isTrue);

    // Another user private 10040: NIP-44 encrypted list to
    // its own key, without public tags.
    final listPrivate = jsonEncode([
      ['30383:rank', provider.publicKey, 'wss://nip85.example.com'],
    ]);
    final private = Event.create(
      otherProvider,
      kind: 10040,
      content: encryptForNip44(
        listPrivate,
        otherProvider.privateKey,
        otherProvider.publicKey,
      ),
      createdAt: now + 7,
    );
    expect((await publish(cProv, private))[2], isTrue);

    // REQ: only the current assertion over Ana; filters by
    // #d (subject), #p (hint) and #k (30385 NIP-73 type).
    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [30382],
      '#d': [ana.publicKey],
    });
    expect(r.events.map((e) => e['id']), [envelopeAnaV2.id]);
    r = await reqUntilEose(cReader, 'q2', {
      'kinds': [30383, 30384, 30385],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      envelopeNote.id,
      envelopeArticle.id,
      envelopeBook.id,
    });
    r = await reqUntilEose(cReader, 'q3', {
      'kinds': [30385],
      '#k': ['isbn'],
    });
    expect(r.events.map((e) => e['id']), [envelopeBook.id]);
    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [10040],
      'authors': [ana.publicKey, otherProvider.publicKey],
    });
    expect(r.events.map((e) => e['id']).toSet(), {providers.id, private.id});
    final servedPrivate = r.events.firstWhere((e) => e['id'] == private.id);
    expect(
      decryptFromNip44(
        servedPrivate['content'] as String,
        otherProvider.privateKey,
        otherProvider.publicKey,
      ),
      listPrivate,
    );
    print(
      'REQ: current replacement, exact #d/#k, 10040 '
      'público y privado descifra',
    );

    // Invalid shape: neither gets in nor is stored.
    final invalid = <(String, int, List<List<String>>, String)>[
      (
        '30382 sin d',
        30382,
        [
          ['rank', '1'],
        ],
        '',
      ),
      (
        '30382 d no hex',
        30382,
        [
          ['d', 'ana'],
          ['rank', '1'],
        ],
        '',
      ),
      (
        'rank 101',
        30382,
        [
          ['d', ana.publicKey],
          ['rank', '101'],
        ],
        '',
      ),
      (
        'rank no entero',
        30382,
        [
          ['d', ana.publicKey],
          ['rank', 'ochenta'],
        ],
        '',
      ),
      (
        'followers duplicado',
        30382,
        [
          ['d', ana.publicKey],
          ['followers', '1'],
          ['followers', '2'],
        ],
        '',
      ),
      (
        'followers en 30383',
        30383,
        [
          ['d', note.id],
          ['followers', '1'],
        ],
        '',
      ),
      (
        'sin resultado',
        30382,
        [
          ['d', ana.publicKey],
          ['alt', 'aserción'],
        ],
        '',
      ),
      (
        'p de otro sujeto',
        30382,
        [
          ['d', ana.publicKey],
          ['p', provider.publicKey],
          ['rank', '1'],
        ],
        '',
      ),
      (
        'hint p http',
        30382,
        [
          ['d', ana.publicKey],
          ['p', ana.publicKey, 'https://relay.example.com'],
          ['rank', '1'],
        ],
        '',
      ),
      (
        'horas activas 25',
        30382,
        [
          ['d', ana.publicKey],
          ['active_hours_start', '25'],
        ],
        '',
      ),
      (
        '30384 coordenada kind 1',
        30384,
        [
          ['d', '1:${ana.publicKey}:x'],
          ['rank', '1'],
        ],
        '',
      ),
      (
        '30385 sin k',
        30385,
        [
          ['d', 'isbn:9783161484100'],
          ['rank', '1'],
        ],
        '',
      ),
      (
        '30385 k no coincide',
        30385,
        [
          ['d', 'isbn:9783161484100'],
          ['k', 'web'],
          ['rank', '1'],
        ],
        '',
      ),
      (
        '30385 d no normalizado',
        30385,
        [
          ['d', 'https://EXAMPLE.com/pagina#frag'],
          ['k', 'web'],
          ['rank', '1'],
        ],
        '',
      ),
      (
        '10040 kind malo',
        10040,
        [
          ['30386:rank', provider.publicKey, 'wss://x.example.com'],
        ],
        '',
      ),
      (
        '10040 tag de otro kind',
        10040,
        [
          ['30383:followers', provider.publicKey, 'wss://x.example.com'],
        ],
        '',
      ),
      (
        '10040 pubkey no hex',
        10040,
        [
          ['30382:rank', 'proveedor', 'wss://x.example.com'],
        ],
        '',
      ),
      (
        '10040 relay http',
        10040,
        [
          ['30382:rank', provider.publicKey, 'https://x.example.com'],
        ],
        '',
      ),
      (
        '10040 sin relay',
        10040,
        [
          ['30382:rank', provider.publicKey],
        ],
        '',
      ),
      (
        '10040 duplicada',
        10040,
        [
          ['30382:rank', provider.publicKey, 'wss://x.example.com'],
          ['30382:rank', provider.publicKey, 'wss://x.example.com'],
        ],
        '',
      ),
      ('10040 lista en texto plano', 10040, [], listPrivate),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, kind, tags, content) = invalid[i];
      final ev = Event.create(
        provider,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: now + 20 + i,
      );
      final ok = await publish(cProv, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-85'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q5', {
      'kinds': [30382, 30383, 30384, 30385, 10040],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      envelopeAnaV2.id,
      envelopeNote.id,
      envelopeArticle.id,
      envelopeBook.id,
      providers.id,
      private.id,
    });
    print('only the 6 current valid ones stored');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(85));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
