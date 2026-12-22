// NIP-60 Cashu wallet test over WebSocket: Ana encrypts to her
// own key (real NIP-44) the 17375 wallet (wallet privkey
// + two mints inside), a 7375 token with spec proofs,
// 7376 history with public e redeemed and a 7374 quote
// with mint+expiration. Arrives live, is asked by
// authors+kinds as the spec mandates and what is served decrypts to what was
// encrypted. The wallet is replaced (17375 replaceable) and
// an old version does not clobber the new one; spending deletes the token
// with kind 5 + k 7375 and the tombstone prevents resurrection.
// Rejections without storing: plaintext content in the four
// kinds, public privkey/mint tag in 17375, mint tag in 7375,
// public e created/destroyed or malformed redeemed in 7376,
// quote without mint / non-http(s) mint / repeated mint / without
// expiration / with leaking tag. NIP-11 declares 60 (not
// 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-60: wallet 17375, token 7375, history 7376, quote 7374', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cReader = await rt.connect();

    String encrypt(String text) =>
        encryptForNip44(text, ana.privateKey, ana.publicKey);

    cReader.send([
      'REQ',
      'cashu',
      {
        'kinds': [17375, 7375, 7376, 7374],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // Spec wallet: privkey + mints inside the encryption.
    final walletJson = jsonEncode([
      ['privkey', 'ab' * 32],
      ['mint', 'https://mint1.example.com'],
      ['mint', 'https://mint2.example.com'],
    ]);
    final wallet = Event.create(
      ana,
      kind: 17375,
      content: encrypt(walletJson),
      createdAt: now,
    );
    expect((await publish(cAna, wallet))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect((live[2] as Map)['id'], wallet.id);
    // What is broadcast is encrypted: the privkey does not travel in clear.
    expect((live[2] as Map)['content'], isNot(contains('ab' * 32)));

    // Token with the spec example proof.
    final tokenJson = jsonEncode({
      'mint': 'https://stablenut.example.com',
      'unit': 'sat',
      'proofs': [
        {
          'id': '005c2502034d4f12',
          'amount': 1,
          'secret': 'z+zyxAVLRqN9lEjxuNPSyRJzEstbl69Jc1vtimvtkPg=',
          'C':
              '0241d98a8197ef238a192d47edf191a9de78b657308937b4f7dd0aa'
              '53beae72c46',
        },
      ],
      'del': ['cd' * 32],
    });
    final token = Event.create(
      ana,
      kind: 7375,
      content: encrypt(tokenJson),
      createdAt: now + 1,
    );
    expect((await publish(cAna, token))[2], isTrue);
    expect(((await cReader.next())[2] as Map)['id'], token.id);

    // History: direction/amount/e created inside, e redeemed
    // public (the collected nutzap, made-up but hex64 id).
    final nutzapId = 'ef' * 32;
    final history = Event.create(
      ana,
      kind: 7376,
      content: encrypt(
        jsonEncode([
          ['direction', 'in'],
          ['amount', '1'],
          ['unit', 'sat'],
          ['e', token.id, '', 'created'],
        ]),
      ),
      tags: [
        ['e', nutzapId, 'wss://relay.example.com', 'redeemed'],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cAna, history))[2], isTrue);
    expect(((await cReader.next())[2] as Map)['id'], history.id);

    // Pending quote with mint + expiration in 2 weeks.
    final quote = Event.create(
      ana,
      kind: 7374,
      content: encrypt('quote-id-de-ejemplo'),
      tags: [
        ['expiration', '${now + 14 * 24 * 3600}'],
        ['mint', 'https://mint1.example.com'],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cAna, quote))[2], isTrue);
    expect(((await cReader.next())[2] as Map)['id'], quote.id);
    cReader.send(['CLOSE', 'cashu']);

    // Spec flow: authors + kinds, without AUTH. What is served
    // decrypts with Ana key to what she encrypted.
    final request = await reqUntilEose(cAna, 'mi-billetera', {
      'kinds': [17375, 7375],
      'authors': [ana.publicKey],
    });
    expect(
      request.events.map((e) => e['id']),
      containsAll([wallet.id, token.id]),
    );
    final served = request.events.firstWhere((e) => e['id'] == wallet.id);
    expect(
      decryptFromNip44(
        served['content'] as String,
        ana.privateKey,
        ana.publicKey,
      ),
      walletJson,
    );

    // The public e redeemed is filtered by #e.
    final byRedeemed = await reqUntilEose(cAna, 'redeemed', {
      'kinds': [7376],
      '#e': [nutzapId],
    });
    expect(byRedeemed.events.single['id'], history.id);

    // Wallet replacement: the new one clobbers, the late old one does not.
    final wallet2 = Event.create(
      ana,
      kind: 17375,
      content: encrypt(
        jsonEncode([
          ['privkey', 'ab' * 32],
          ['mint', 'https://mint3.example.com'],
        ]),
      ),
      createdAt: now + 10,
    );
    expect((await publish(cAna, wallet2))[2], isTrue);
    final old = Event.create(
      ana,
      kind: 17375,
      content: encrypt(walletJson),
      createdAt: now + 5,
    );
    final okOld = await publish(cAna, old);
    expect(okOld[2], isTrue);
    expect(okOld[3], contains('duplicate'));
    final afterReplacement = await reqUntilEose(cAna, 'billetera-actual', {
      'kinds': [17375],
      'authors': [ana.publicKey],
    });
    expect(afterReplacement.events.single['id'], wallet2.id);

    // Spending: kind 5 with k 7375 deletes the token and it does not resurrect.
    final deleted = Event.create(
      ana,
      kind: 5,
      content: '',
      tags: [
        ['e', token.id],
        ['k', '7375'],
      ],
      createdAt: now + 20,
    );
    expect((await publish(cAna, deleted))[2], isTrue);
    final afterSpend = await reqUntilEose(cAna, 'tokens', {
      'kinds': [7375],
      'authors': [ana.publicKey],
    });
    expect(afterSpend.events, isEmpty);
    final okZombie = await publish(cAna, token);
    expect(okZombie[2], isFalse);
    expect(okZombie[3], contains('NIP-09'));

    // Rejections: broken shape neither gets in nor is stored.
    final encrypted = encrypt('lo que sea');
    final rejections = <(int, String, List<List<String>>)>[
      // Plaintext in the four kinds (privkey/proofs in clear).
      (17375, walletJson, []),
      (7375, tokenJson, []),
      (7376, '[["direction","out"],["amount","4"]]', []),
      (
        7374,
        'quote-id-en-claro',
        [
          ['expiration', '${now + 3600}'],
          ['mint', 'https://mint1.example.com'],
        ],
      ),
      // Public tags leaking the encrypted stuff.
      (
        17375,
        encrypted,
        [
          ['privkey', 'ab' * 32],
        ],
      ),
      (
        17375,
        encrypted,
        [
          ['mint', 'https://mint1.example.com'],
        ],
      ),
      (
        7375,
        encrypted,
        [
          ['mint', 'https://mint1.example.com'],
        ],
      ),
      (
        7376,
        encrypted,
        [
          ['e', token.id, '', 'created'],
        ],
      ),
      (
        7376,
        encrypted,
        [
          ['e', token.id, '', 'destroyed'],
        ],
      ),
      (
        7376,
        encrypted,
        [
          ['direction', 'out'],
        ],
      ),
      // Malformed e redeemed: without mark, non-hex id, http hint.
      (
        7376,
        encrypted,
        [
          ['e', nutzapId],
        ],
      ),
      (
        7376,
        encrypted,
        [
          ['e', 'no-hex', '', 'redeemed'],
        ],
      ),
      (
        7376,
        encrypted,
        [
          ['e', nutzapId, 'https://relay.example.com', 'redeemed'],
        ],
      ),
      // Quote: without mint, non-http(s) mint, repeated mint, without
      // expiration, tag leaking the quote-id.
      (
        7374,
        encrypted,
        [
          ['expiration', '${now + 3600}'],
        ],
      ),
      (
        7374,
        encrypted,
        [
          ['expiration', '${now + 3600}'],
          ['mint', 'ftp://mint.example.com'],
        ],
      ),
      (
        7374,
        encrypted,
        [
          ['expiration', '${now + 3600}'],
          ['mint', 'https://mint1.example.com'],
          ['mint', 'https://mint2.example.com'],
        ],
      ),
      (
        7374,
        encrypted,
        [
          ['mint', 'https://mint1.example.com'],
        ],
      ),
      (
        7374,
        encrypted,
        [
          ['expiration', '${now + 3600}'],
          ['mint', 'https://mint1.example.com'],
          ['quote', 'quote-id-en-claro'],
        ],
      ),
    ];
    for (var i = 0; i < rejections.length; i++) {
      final (kind, content, tags) = rejections[i];
      final e = Event.create(
        ana,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: now + 30 + i,
      );
      final ok = await publish(cAna, e);
      expect(ok[2], isFalse, reason: 'rejection $i kind $kind: $ok');
      expect(ok[3], contains('NIP-60'), reason: 'rejection $i: $ok');
    }
    // Nothing rejected was stored: wallet2,
    // history and quote remain.
    final remain = await reqUntilEose(cAna, 'quedan', {
      'kinds': [17375, 7375, 7376, 7374],
      'authors': [ana.publicKey],
    });
    expect(
      remain.events.map((e) => e['id']),
      containsAll([wallet2.id, history.id, quote.id]),
    );
    expect(remain.events, hasLength(3));

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(60));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
