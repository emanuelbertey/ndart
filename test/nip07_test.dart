// NIP-07: client `window.nostr` window. Mandatory
// getPublicKey (hex) and signEvent (adds id/pubkey/sig without
// mutating the input); optional nip44 encrypt/decrypt round
// trip between two windows and absent nip04 (null, optional
// and deprecated). Invalid input is not signed. Over WebSocket:
// the note signed by the window gets in, is broadcast and downloaded
// by REQ; the relay never sees the private key. NIP-11 declares 7.
import 'package:ndart/keys.dart';
import 'package:ndart/nip07.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('getPublicKey, signEvent and nip44 between windows', () async {
    final keysAna = NostrKeys.generate();
    final NostrWindow ana = LocalNostrWindow(keysAna);
    final NostrWindow beto = LocalNostrWindow(NostrKeys.generate());
    final pubAna = await ana.getPublicKey();
    final pubBeto = await beto.getPublicKey();
    expect(pubAna, keysAna.publicKey);
    expect(pubAna, matches(RegExp(r'^[0-9a-f]{64}$')));

    final tags = <List<String>>[
      ['t', 'nip07'],
    ];
    final withoutSign = UnsignedEvent(
      createdAt: 1700000000,
      kind: 1,
      tags: tags,
      content: 'hola ventana',
    );
    // Mutating the caller's list does not change what is signed.
    tags[0][1] = 'tocado';
    tags.add(['p', pubBeto]);
    final signed = await ana.signEvent(withoutSign);
    expect(signed.pubkey, pubAna);
    expect(signed.tags, [
      ['t', 'nip07'],
    ]);
    expect(signed.id, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(signed.sig, matches(RegExp(r'^[0-9a-f]{128}$')));
    expect(signed.validate(), isNull);

    // From the page object: extra id/pubkey/sig are
    // ignored, the signer sets them.
    final fromPage = UnsignedEvent.fromJson({
      'created_at': 1700000001,
      'kind': 1,
      'tags': [
        ['t', 'web'],
      ],
      'content': 'desde la página',
      'id': '00' * 32,
      'pubkey': pubBeto,
      'sig': '00' * 64,
    });
    final signed2 = await ana.signEvent(fromPage);
    expect(signed2.pubkey, pubAna);
    expect(signed2.id, isNot('00' * 32));
    expect(signed2.validate(), isNull);
    expect(fromPage.toJson().keys, ['created_at', 'kind', 'tags', 'content']);

    // Optional nip44 present: round trip between windows, and
    // a third party does not decrypt what was encrypted for Beto.
    expect(ana.nip44, isNotNull);
    final encrypted = await ana.nip44!.encrypt(pubBeto, 'secreto de ventana');
    expect(encrypted, isNot(contains('secreto')));
    expect(await beto.nip44!.decrypt(pubAna, encrypted), 'secreto de ventana');
    final NostrWindow spy = LocalNostrWindow(NostrKeys.generate());
    await expectLater(spy.nip44!.decrypt(pubAna, encrypted), throwsA(anything));
    // Optional nip04 absent: checkable null, not plaintext.
    expect(ana.nip04, isNull);

    // Invalid input: not signed halfway.
    expect(
      () => UnsignedEvent(createdAt: -1, kind: 1, content: 'x'),
      throwsArgumentError,
    );
    expect(
      () => UnsignedEvent(createdAt: 1, kind: 65536, content: 'x'),
      throwsArgumentError,
    );
    expect(
      () => UnsignedEvent(createdAt: 1, kind: 1, tags: [[]], content: 'x'),
      throwsArgumentError,
    );
    for (final bad in [
      'no-objeto',
      {'created_at': 'ayer', 'kind': 1, 'tags': [], 'content': 'x'},
      {'created_at': 1, 'kind': 1.5, 'tags': [], 'content': 'x'},
      {
        'created_at': 1,
        'kind': 1,
        'tags': [
          ['t', 7],
        ],
        'content': 'x',
      },
      {'created_at': 1, 'kind': 1, 'tags': 't', 'content': 'x'},
      {'created_at': 1, 'kind': 1, 'tags': []},
    ]) {
      expect(
        () => UnsignedEvent.fromJson(bad),
        throwsFormatException,
        reason: '$bad',
      );
    }
    await expectLater(ana.nip44!.encrypt('no-es-hex', 'x'), throwsA(anything));
  });

  test('NIP-07 over WebSocket: signed by window, served by relay', () async {
    final rt = await start();
    addTearDown(rt.close);
    final window = LocalNostrWindow(NostrKeys.generate());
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

    final note = await window.signEvent(
      UnsignedEvent(
        createdAt: now,
        kind: 1,
        tags: [
          ['t', 'nip07'],
        ],
        content: 'firmado sin mostrar la privada',
      ),
    );
    expect((await publish(cAuthor, note))[2], isTrue);
    final liveReceived = await reader.next();
    expect(liveReceived[2]['id'], note.id);
    expect(liveReceived[2]['pubkey'], await window.getPublicKey());
    reader.send(['CLOSE', 'vivo']);

    final r = await reqUntilEose(reader, 'guardada', {
      'authors': [note.pubkey],
      '#t': ['nip07'],
    });
    expect(r.events.map((e) => e['id']), [note.id]);

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(7));
  });
}
