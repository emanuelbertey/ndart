// NIP-87 ecash mint discovery test over WebSocket:
// a Cashu mint publishes its 38172 announcement (d = mint pubkey,
// https u, nuts, n mainnet, JSON metadata) and a federation
// its 38173 (d = federation id, two fed11 invitations,
// modules, n signet, empty content, unknown alt that
// passes); Ana recommends the Cashu and Beto the Fedimint with
// 38000 (k + d + marked u + a to the coordinate with hint and
// mark, review in content). Arrives live and is queried by
// `#k`, `#d` and `#u` (the spec flow: recommendations from
// your network and from there to the announcement). Announcement and recommendation
// replace by author+kind+d. Rejections without storing or clobbering
// the valid: without d / duplicate d / d with spaces, announcement
// without u, u of the other shape (fed11 in Cashu, https in
// Fedimint), crossed mark, repeated u, nuts with spaces /
// repeated / zero, modules in Cashu, nuts in Fedimint, unknown
// or duplicate network, content that is not a JSON object,
// recommendation without k / k from another kind / duplicate k, a from
// another kind / another d / non-hex pubkey / http hint / crossed
// mark. NIP-11 declares 87 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test(
    'NIP-87: announcements 38172/38173, recommendations 38000 and filters',
    () async {
      final rt = await start();
      addTearDown(rt.close);
      final mintCashu = NostrKeys.generate();
      final federation = NostrKeys.generate();
      final ana = NostrKeys.generate();
      final beto = NostrKeys.generate();
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final cMint = await rt.connect();
      final cFed = await rt.connect();
      final cAna = await rt.connect();
      final cBeto = await rt.connect();
      final cReader = await rt.connect();

      const dCashu =
          '02abababababababababababababababababababababababababababababababab';
      const dFed =
          'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd';
      const urlCashu = 'https://cashu.example.com';

      cReader.send([
        'REQ',
        'mints',
        {
          'kinds': [38000, 38172, 38173],
        },
      ]);
      expect((await cReader.next())[0], 'EOSE');

      // Spec Cashu announcement, with metadata in content.
      final announcementCashu = Event.create(
        mintCashu,
        kind: 38172,
        content: jsonEncode({'name': 'Mint de ejemplo'}),
        tags: [
          ['d', dCashu],
          ['u', urlCashu],
          ['nuts', '1,2,3,4,5,6,7'],
          ['n', 'mainnet'],
        ],
        createdAt: now,
      );
      expect((await publish(cMint, announcementCashu))[2], isTrue);
      final live = await cReader.next();
      expect(live[0], 'EVENT');
      expect(live[2]['id'], announcementCashu.id);
      print('live Cashu announcement 38172: OK');
      cReader.send(['CLOSE', 'mints']);

      // Fedimint announcement: two invitations, empty content.
      final announcementFed = Event.create(
        federation,
        kind: 38173,
        content: '',
        tags: [
          ['d', dFed],
          ['u', 'fed11abc123'],
          ['u', 'fed11xyz789'],
          ['modules', 'lightning,wallet,mint'],
          ['n', 'signet'],
          ['alt', 'Federación de ejemplo'],
        ],
        createdAt: now + 10,
      );
      expect((await publish(cFed, announcementFed))[2], isTrue);

      // Recommendations with marked u/a as in the spec.
      final recAna = Event.create(
        ana,
        kind: 38000,
        content: 'Confío en este mint',
        tags: [
          ['k', '38172'],
          ['d', dCashu],
          ['u', urlCashu, 'cashu'],
          [
            'a',
            '38172:${mintCashu.publicKey}:$dCashu',
            'wss://relay.example.com',
            'cashu',
          ],
        ],
        createdAt: now + 20,
      );
      expect((await publish(cAna, recAna))[2], isTrue);
      final recBeto = Event.create(
        beto,
        kind: 38000,
        content: '',
        tags: [
          ['k', '38173'],
          ['d', dFed],
          ['u', 'fed11abc123', 'fedimint'],
          ['a', '38173:${federation.publicKey}:$dFed'],
        ],
        createdAt: now + 30,
      );
      expect((await publish(cBeto, recBeto))[2], isTrue);

      // Spec flow: recommendations by #k, announcement by #d.
      var r = await reqUntilEose(cReader, 'q1', {
        'kinds': [38000],
        '#k': ['38173'],
      });
      expect(r.events.map((e) => e['id']).toSet(), {recBeto.id});
      r = await reqUntilEose(cReader, 'q2', {
        '#d': [dCashu],
      });
      expect(r.events.map((e) => e['id']).toSet(), {
        announcementCashu.id,
        recAna.id,
      });
      r = await reqUntilEose(cReader, 'q3', {
        '#u': [urlCashu],
      });
      expect(r.events.map((e) => e['id']).toSet(), {
        announcementCashu.id,
        recAna.id,
      });
      print('#k, #d and #u filters: OK');

      // Addressable replacement: new announcement and recommendation
      // clobber the previous ones with the same d.
      final announcementCashu2 = Event.create(
        mintCashu,
        kind: 38172,
        content: '',
        tags: [
          ['d', dCashu],
          ['u', urlCashu],
          ['nuts', '1,2,3,4,5,6,7,8,9,10,11,12'],
          ['n', 'mainnet'],
        ],
        createdAt: now + 40,
      );
      expect((await publish(cMint, announcementCashu2))[2], isTrue);
      final recAna2 = Event.create(
        ana,
        kind: 38000,
        content: 'Sigue andando bien',
        tags: [
          ['k', '38172'],
          ['d', dCashu],
          ['a', '38172:${mintCashu.publicKey}:$dCashu'],
        ],
        createdAt: now + 50,
      );
      expect((await publish(cAna, recAna2))[2], isTrue);
      r = await reqUntilEose(cReader, 'q4', {
        '#d': [dCashu],
      });
      expect(r.events.map((e) => e['id']).toSet(), {
        announcementCashu2.id,
        recAna2.id,
      });
      print('replacement by author+kind+d: OK');

      // Rejections: invalid shape neither stored nor clobbers the valid.
      final invalid = <(String, NostrKeys, int, String, List<List<String>>)>[
        (
          'anuncio sin d',
          mintCashu,
          38172,
          '',
          [
            ['u', urlCashu],
          ],
        ),
        (
          'd duplicado',
          mintCashu,
          38172,
          '',
          [
            ['d', dCashu],
            ['d', dCashu],
            ['u', urlCashu],
          ],
        ),
        (
          'd con espacios',
          mintCashu,
          38172,
          '',
          [
            ['d', 'mint de ejemplo'],
            ['u', urlCashu],
          ],
        ),
        (
          'anuncio sin u',
          mintCashu,
          38172,
          '',
          [
            ['d', dCashu],
            ['nuts', '1,2'],
          ],
        ),
        (
          'u Cashu no es URL',
          mintCashu,
          38172,
          '',
          [
            ['d', dCashu],
            ['u', 'cashu.example.com'],
          ],
        ),
        (
          'u Cashu es fed11',
          mintCashu,
          38172,
          '',
          [
            ['d', dCashu],
            ['u', 'fed11abc123'],
          ],
        ),
        (
          'u Fedimint es https',
          federation,
          38173,
          '',
          [
            ['d', dFed],
            ['u', 'https://fed.example.com'],
          ],
        ),
        (
          'marca cruzada en anuncio',
          mintCashu,
          38172,
          '',
          [
            ['d', dCashu],
            ['u', urlCashu, 'fedimint'],
          ],
        ),
        (
          'u repetido',
          federation,
          38173,
          '',
          [
            ['d', dFed],
            ['u', 'fed11abc123'],
            ['u', 'fed11abc123'],
          ],
        ),
        (
          'nuts con espacios',
          mintCashu,
          38172,
          '',
          [
            ['d', dCashu],
            ['u', urlCashu],
            ['nuts', '1, 2, 3'],
          ],
        ),
        (
          'nuts repetido',
          mintCashu,
          38172,
          '',
          [
            ['d', dCashu],
            ['u', urlCashu],
            ['nuts', '1,2,2'],
          ],
        ),
        (
          'nuts cero',
          mintCashu,
          38172,
          '',
          [
            ['d', dCashu],
            ['u', urlCashu],
            ['nuts', '0,1'],
          ],
        ),
        (
          'modules en Cashu',
          mintCashu,
          38172,
          '',
          [
            ['d', dCashu],
            ['u', urlCashu],
            ['modules', 'mint'],
          ],
        ),
        (
          'nuts en Fedimint',
          federation,
          38173,
          '',
          [
            ['d', dFed],
            ['u', 'fed11abc123'],
            ['nuts', '1,2'],
          ],
        ),
        (
          'red desconocida',
          mintCashu,
          38172,
          '',
          [
            ['d', dCashu],
            ['u', urlCashu],
            ['n', 'bitcoin'],
          ],
        ),
        (
          'red duplicada',
          mintCashu,
          38172,
          '',
          [
            ['d', dCashu],
            ['u', urlCashu],
            ['n', 'mainnet'],
            ['n', 'testnet'],
          ],
        ),
        (
          'content no JSON',
          mintCashu,
          38172,
          'Mint de ejemplo',
          [
            ['d', dCashu],
            ['u', urlCashu],
          ],
        ),
        (
          'content JSON lista',
          mintCashu,
          38172,
          '["Mint"]',
          [
            ['d', dCashu],
            ['u', urlCashu],
          ],
        ),
        (
          'recomendación sin k',
          ana,
          38000,
          '',
          [
            ['d', dCashu],
            ['u', urlCashu],
          ],
        ),
        (
          'k de otro kind',
          ana,
          38000,
          '',
          [
            ['k', '1'],
            ['d', dCashu],
          ],
        ),
        (
          'k duplicado',
          ana,
          38000,
          '',
          [
            ['k', '38172'],
            ['k', '38173'],
            ['d', dCashu],
          ],
        ),
        (
          'a de otro kind',
          ana,
          38000,
          '',
          [
            ['k', '38172'],
            ['d', dCashu],
            ['a', '38173:${mintCashu.publicKey}:$dCashu'],
          ],
        ),
        (
          'a de otro d',
          ana,
          38000,
          '',
          [
            ['k', '38172'],
            ['d', dCashu],
            ['a', '38172:${mintCashu.publicKey}:otro-mint'],
          ],
        ),
        (
          'a pubkey no hex',
          ana,
          38000,
          '',
          [
            ['k', '38172'],
            ['d', dCashu],
            ['a', '38172:no-es-pubkey:$dCashu'],
          ],
        ),
        (
          'a hint http',
          ana,
          38000,
          '',
          [
            ['k', '38172'],
            ['d', dCashu],
            [
              'a',
              '38172:${mintCashu.publicKey}:$dCashu',
              'https://relay.example.com',
            ],
          ],
        ),
        (
          'a marca cruzada',
          ana,
          38000,
          '',
          [
            ['k', '38172'],
            ['d', dCashu],
            [
              'a',
              '38172:${mintCashu.publicKey}:$dCashu',
              'wss://relay.example.com',
              'fedimint',
            ],
          ],
        ),
        (
          'u marca cruzada en recomendación',
          ana,
          38000,
          '',
          [
            ['k', '38172'],
            ['d', dCashu],
            ['u', urlCashu, 'fedimint'],
          ],
        ),
        (
          'u forma cruzada en recomendación',
          beto,
          38000,
          '',
          [
            ['k', '38173'],
            ['d', dFed],
            ['u', 'https://fed.example.com'],
          ],
        ),
      ];
      for (var i = 0; i < invalid.length; i++) {
        final (name, keys, kind, content, tags) = invalid[i];
        final ev = Event.create(
          keys,
          kind: kind,
          content: content,
          tags: tags,
          createdAt: now + 100 + i,
        );
        final client = keys == mintCashu
            ? cMint
            : keys == federation
            ? cFed
            : keys == ana
            ? cAna
            : cBeto;
        final ok = await publish(client, ev);
        expect(ok[2], isFalse, reason: name);
        expect(ok[3], contains('NIP-87'), reason: name);
        print('rejection $name: ${ok[3]}');
      }
      r = await reqUntilEose(cReader, 'q5', {
        'kinds': [38000, 38172, 38173],
      });
      expect(r.events.map((e) => e['id']).toSet(), {
        announcementCashu2.id,
        announcementFed.id,
        recAna2.id,
        recBeto.id,
      });
      print('the invalid ones were neither stored nor clobbered the valid: OK');

      final info = await rt.info11();
      print('supported_nips: ${info['supported_nips']}');
      expect(info['supported_nips'], contains(87));
      expect(info['supported_nips'], contains(65));
      expect(info['supported_nips'], contains(66));
    },
  );
}
