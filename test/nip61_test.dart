/// NIP-61 nutzaps test over WebSocket: Beto publishes his 10019
/// info (relays, mints with units, wallet P2PK pubkey
/// distinct from his identity), Ana nutzaps him a note with two
/// P2PK proofs locked to that key (one with dleq) and another
/// nutzap to an article by `a` coordinate; arrives live, is
/// asked as the spec mandates (`#p` + `#u`), the info is replaced
/// (with pubkey already prefixed `02`) without the old one clobbering, and the
/// collection is in 7376 history with `e` redeemed + sender `p`.
/// Rejections without storing: info without relay/mint/pubkey,
/// pubkey = identity, repeated mints/relays or with foreign
/// scheme, uppercase unit; nutzap without proof, proof without
/// P2PK lock / data without `02` / malformed nonce, amount, id, C or dleq,
/// witness field, mixed locks, repeated proof,
/// without `u`/`p`, duplicate `u`/`p`/`unit`/`e`, `k` without `e`/`a`
/// or not matching the coordinate, `a` to regular kind; and
/// `p` in 7376 without redeemed or non-hex. NIP-11 declares 61 (not
/// 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-61: info 10019, nutzap 9321 P2PK, collection 7376', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final wallet = NostrKeys.generate(); // P2PK key, not identity
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();

    String proof({
      int amount = 1,
      String id = '000a93d6f8a1d2c4',
      String? lock,
      String nonce =
          'b00bdd0467b0090a25bdf2d2f0d45ac4e355c482c1418350f273a04fedaaee83',
      String c =
          '02277c66191736eb72fce9d975d08e3191f8f96afb73ab1eec37e4465683066d3f',
      bool dleq = false,
    }) =>
        jsonEncode({
          'amount': amount,
          'C': c,
          'id': id,
          'secret': jsonEncode([
            'P2PK',
            {'nonce': nonce, 'data': '02${lock ?? wallet.publicKey}'}
          ]),
          if (dleq) 'dleq': {'e': 'aa' * 32, 's': 'bb' * 32, 'r': 'cc' * 32},
        });

    cReader.send([
      'REQ',
      'nutzaps',
      {
        'kinds': [10019, 9321, 7376]
      }
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // Beto note that Ana will nutzap.
    final note =
        Event.create(beto, kind: 1, content: 'gran idea', createdAt: now);
    expect((await publish(cBeto, note))[2], isTrue);

    // Spec 10019 info: relays, mints with units, pubkey.
    final info = Event.create(beto,
        kind: 10019,
        content: '',
        tags: [
          ['relay', 'wss://relay1.example.com'],
          ['relay', 'wss://relay2.example.com'],
          ['mint', 'https://mint1.example.com', 'usd', 'sat'],
          ['mint', 'https://mint2.example.com', 'sat'],
          ['pubkey', wallet.publicKey],
        ],
        createdAt: now + 1);
    expect((await publish(cBeto, info))[2], isTrue);
    var live = await cReader.next();
    expect(live[0], 'EVENT');
    expect((live[2] as Map)['id'], info.id);

    // Ana nutzap: two proofs (2 + 1 sat) locked to Beto
    // wallet key, one with dleq.
    final nutzap = Event.create(ana,
        kind: 9321,
        content: 'Thanks for this great idea.',
        tags: [
          ['proof', proof(amount: 2)],
          [
            'proof',
            proof(amount: 1, nonce: '11' * 32, c: '03${'22' * 32}', dleq: true)
          ],
          ['unit', 'sat'],
          ['u', 'https://mint1.example.com'],
          ['e', note.id, 'wss://relay1.example.com'],
          ['k', '1'],
          ['p', beto.publicKey],
        ],
        createdAt: now + 2);
    expect((await publish(cAna, nutzap))[2], isTrue);
    live = await cReader.next();
    expect((live[2] as Map)['id'], nutzap.id);

    // Spec reception flow: kinds + #p + #u.
    final received = await reqUntilEose(cBeto, 'mis-nutzaps', {
      'kinds': [9321],
      '#p': [beto.publicKey],
      '#u': ['https://mint1.example.com'],
    });
    expect(received.events.single['id'], nutzap.id);
    final fromOtherMint = await reqUntilEose(cBeto, 'otro-mint', {
      'kinds': [9321],
      '#p': [beto.publicKey],
      '#u': ['https://mint2.example.com'],
    });
    expect(fromOtherMint.events, isEmpty);

    // Nutzap to an article by a coordinate, in usd.
    final nutzapArticle = Event.create(ana,
        kind: 9321,
        content: '',
        tags: [
          ['proof', proof(nonce: '33' * 32, c: '02${'44' * 32}')],
          ['unit', 'usd'],
          ['u', 'https://mint1.example.com'],
          ['a', '30023:${beto.publicKey}:mi-articulo'],
          ['k', '30023'],
          ['p', beto.publicKey],
        ],
        createdAt: now + 3);
    expect((await publish(cAna, nutzapArticle))[2], isTrue);
    live = await cReader.next();
    expect((live[2] as Map)['id'], nutzapArticle.id);

    // Collection: 7376 history encrypted to Beto, e redeemed + p Ana.
    final payment = Event.create(beto,
        kind: 7376,
        content: encryptForNip44(
            jsonEncode([
              ['direction', 'in'],
              ['amount', '3'],
              ['unit', 'sat'],
            ]),
            beto.privateKey,
            beto.publicKey),
        tags: [
          ['e', nutzap.id, 'wss://relay1.example.com', 'redeemed'],
          ['p', ana.publicKey],
        ],
        createdAt: now + 4);
    expect((await publish(cBeto, payment))[2], isTrue);
    live = await cReader.next();
    expect((live[2] as Map)['id'], payment.id);
    final byBroadcaster = await reqUntilEose(cAna, 'cobrados', {
      'kinds': [7376],
      '#p': [ana.publicKey],
    });
    expect(byBroadcaster.events.single['id'], payment.id);

    // Info replacement (pubkey already with 02) and late old one.
    final info2 = Event.create(beto,
        kind: 10019,
        content: '',
        tags: [
          ['relay', 'wss://relay1.example.com'],
          ['mint', 'https://mint3.example.com', 'sat'],
          ['pubkey', '02${wallet.publicKey}'],
        ],
        createdAt: now + 10);
    expect((await publish(cBeto, info2))[2], isTrue);
    live = await cReader.next();
    expect((live[2] as Map)['id'], info2.id);
    final old = Event.create(beto,
        kind: 10019,
        content: '',
        tags: [
          ['relay', 'wss://relay1.example.com'],
          ['mint', 'https://mint1.example.com', 'sat'],
          ['pubkey', wallet.publicKey],
        ],
        createdAt: now + 5);
    final okOld = await publish(cBeto, old);
    expect(okOld[2], isTrue);
    expect(okOld[3], contains('duplicate'));
    final infoCurrent = await reqUntilEose(cAna, 'info-beto', {
      'kinds': [10019],
      'authors': [beto.publicKey],
    });
    expect(infoCurrent.events.single['id'], info2.id);
    cReader.send(['CLOSE', 'nutzaps']);

    // Rejections: broken shape neither gets in nor is stored.
    List<List<String>> infoOk() => [
          ['relay', 'wss://relay1.example.com'],
          ['mint', 'https://mint1.example.com', 'sat'],
          ['pubkey', wallet.publicKey],
        ];
    List<List<String>> nutzapOk() => [
          ['proof', proof()],
          ['u', 'https://mint1.example.com'],
          ['p', beto.publicKey],
        ];
    String proofRaw(Map<String, dynamic> changes) {
      final base = <String, dynamic>{
        'amount': 1,
        'C': '02${'55' * 32}',
        'id': '000a93d6f8a1d2c4',
        'secret': jsonEncode([
          'P2PK',
          {'nonce': '66' * 32, 'data': '02${wallet.publicKey}'}
        ]),
      };
      base.addAll(changes);
      return jsonEncode(base);
    }

    final rejections = <(NostrKeys, int, String, List<List<String>>, String)>[
      // Broken 10019 info.
      (beto, 10019, 'hola', infoOk(), 'NIP-61'),
      (beto, 10019, '', infoOk()..removeAt(0), 'NIP-61'),
      (
        beto,
        10019,
        '',
        [
          ['relay', 'https://relay1.example.com'],
          ...infoOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        beto,
        10019,
        '',
        [
          ['relay', 'wss://relay1.example.com'],
          ...infoOk()
        ],
        'NIP-61'
      ),
      (beto, 10019, '', infoOk()..removeAt(1), 'NIP-61'),
      (
        beto,
        10019,
        '',
        [
          infoOk()[0],
          ['mint', 'wss://mint1.example.com', 'sat'],
          infoOk()[2]
        ],
        'NIP-61'
      ),
      (
        beto,
        10019,
        '',
        [
          ...infoOk(),
          ['mint', 'https://mint1.example.com', 'usd']
        ],
        'NIP-61'
      ),
      (
        beto,
        10019,
        '',
        [
          infoOk()[0],
          ['mint', 'https://mint1.example.com', 'SAT'],
          infoOk()[2]
        ],
        'NIP-61'
      ),
      (beto, 10019, '', infoOk()..removeAt(2), 'NIP-61'),
      (
        beto,
        10019,
        '',
        [
          ...infoOk().sublist(0, 2),
          ['pubkey', beto.publicKey]
        ],
        'NIP-61'
      ),
      (
        beto,
        10019,
        '',
        [
          ...infoOk().sublist(0, 2),
          ['pubkey', '03${wallet.publicKey}']
        ],
        'NIP-61'
      ),
      (
        beto,
        10019,
        '',
        [
          ...infoOk(),
          ['pubkey', ana.publicKey]
        ],
        'NIP-61'
      ),
      // Broken 9321 nutzap: proofs.
      (ana, 9321, '', nutzapOk()..removeAt(0), 'NIP-61'),
      (
        ana,
        9321,
        '',
        [
          ['proof', 'no-json'],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofRaw({'amount': 0})
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofRaw({'id': 'xyz'})
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofRaw({'C': 'no-hex'})
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofRaw({'secret': 'secreto-plano'})
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofRaw({
              'secret': jsonEncode([
                'P2PK',
                {'nonce': '66' * 32, 'data': wallet.publicKey}
              ])
            })
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofRaw({
              'secret': jsonEncode([
                'P2PK',
                {'nonce': 'corto', 'data': '02${wallet.publicKey}'}
              ])
            })
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofRaw({
              'dleq': {'e': 'aa' * 32, 's': 'bb' * 32}
            })
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofRaw({
              'witness': jsonEncode({
                'signatures': ['ab' * 32]
              })
            })
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ['proof', proof()],
          [
            'proof',
            proof(lock: ana.publicKey, nonce: '77' * 32, c: '02${'88' * 32}')
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ['proof', proof()],
          ['proof', proof()],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      // Broken nutzap: routing tags.
      (ana, 9321, '', nutzapOk()..removeAt(1), 'NIP-61'),
      (
        ana,
        9321,
        '',
        [
          nutzapOk()[0],
          ['u', 'wss://mint1.example.com'],
          nutzapOk()[2]
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ...nutzapOk(),
          ['u', 'https://mint2.example.com']
        ],
        'NIP-61'
      ),
      (ana, 9321, '', nutzapOk()..removeAt(2), 'NIP-61'),
      (
        ana,
        9321,
        '',
        [
          ...nutzapOk(),
          ['p', ana.publicKey]
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ...nutzapOk(),
          ['unit', 'SAT']
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ...nutzapOk(),
          ['e', 'no-hex']
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ...nutzapOk(),
          ['k', '1']
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ...nutzapOk(),
          ['a', '30023:${beto.publicKey}:mi-articulo'],
          ['k', '1']
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ...nutzapOk(),
          ['a', '1:${beto.publicKey}:x']
        ],
        'NIP-61'
      ),
      // Collection 7376: p without redeemed / non-hex p (NIP-60).
      (
        beto,
        7376,
        encryptForNip44('x', beto.privateKey, beto.publicKey),
        [
          ['p', ana.publicKey]
        ],
        'NIP-60'
      ),
      (
        beto,
        7376,
        encryptForNip44('x', beto.privateKey, beto.publicKey),
        [
          ['e', nutzap.id, '', 'redeemed'],
          ['p', 'no-hex']
        ],
        'NIP-60'
      ),
    ];
    for (var i = 0; i < rejections.length; i++) {
      final (author, kind, content, tags, nip) = rejections[i];
      final e = Event.create(author,
          kind: kind, content: content, tags: tags, createdAt: now + 30 + i);
      final c = author == ana ? cAna : cBeto;
      final ok = await publish(c, e);
      expect(ok[2], isFalse, reason: 'rejection $i kind $kind: $ok');
      expect(ok[3], contains(nip), reason: 'rejection $i: $ok');
    }
    // Nothing rejected was stored.
    final remain = await reqUntilEose(cAna, 'quedan', {
      'kinds': [10019, 9321, 7376],
    });
    expect(remain.events.map((e) => e['id']),
        containsAll([info2.id, nutzap.id, nutzapArticle.id, payment.id]));
    expect(remain.events, hasLength(4));

    final info11 = await rt.info11();
    print('supported_nips: ${info11['supported_nips']}');
    expect(info11['supported_nips'], contains(61));
    expect(info11['supported_nips'], contains(65));
    expect(info11['supported_nips'], contains(66));
  });
}
