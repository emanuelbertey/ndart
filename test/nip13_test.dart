// NIP-13 test: difficulty = leading zero bits of the id
// (spec examples), mining with nonce tag and commitment,
// relay with no requirement by default (min_pow_difficulty 0) and
// relay with minimum 12 rejecting with `pow:` the unmined,
// what was mined with low commitment (luck), what does not reach
// its commitment, without commitment or with invalid commitment.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/pow.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

/// Mines until [real] with the nonce tag it is given to build.
Event mineWith(
  NostrKeys keys,
  int real,
  List<String> Function(int nonce) tagNonce,
) {
  final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  for (var nonce = 0; ; nonce++) {
    final tags = [tagNonce(nonce)];
    final id = Event.computeId(keys.publicKey, ts, 1, tags, 'pow');
    if (idDifficulty(id) >= real) {
      return Event(
        id: id,
        pubkey: keys.publicKey,
        createdAt: ts,
        kind: 1,
        tags: tags,
        content: 'pow',
        sig: keys.sign(hexToBytes(id)),
      );
    }
  }
}

void main() {
  test('idDifficulty: NIP-13 spec examples', () {
    expect(
      idDifficulty(
        '000000000e9d97a1ab09fc381030b346cdd7a142ad57e6df0b46dc9bef6c7e2d',
      ),
      36,
    );
    expect(idDifficulty('002f${'0' * 60}'), 10);
    expect(
      idDifficulty(
        '000006d8c378af1779d2feebc7603a125d99eca0ccf1085959b307f64e5dd358',
      ),
      21,
    ); // mined note from the spec, commitment 20
    expect(idDifficulty('f${'0' * 63}'), 0);
    expect(idDifficulty('7${'0' * 63}'), 1);
  });

  test(
    'no requirement by default: unmined gets in, NIP-11 declares 13',
    () async {
      final r = await start();
      addTearDown(r.close);
      final c = await r.connect();
      final ana = NostrKeys.generate();
      final note = Event.create(ana, kind: 1, content: 'sin minar');
      final ok = await publish(c, note);
      print('unmined, default relay -> $ok');
      expect(ok[2], isTrue, reason: '$ok');
      final info = await r.info11();
      print(
        'NIP-11 supported_nips: ${info['supported_nips']} '
        'limitation: ${info['limitation']}',
      );
      expect(info['supported_nips'], contains(13));
      expect((info['limitation'] as Map)['min_pow_difficulty'], 0);
    },
  );

  test('minimum 12: pow: to what does not meet, mined does get in', () async {
    final r = await start(minPowDifficulty: 12);
    addTearDown(r.close);
    final c = await r.connect();
    final ana = NostrKeys.generate();

    Future<void> rejected(Event e, String what) async {
      final ok = await publish(c, e);
      print('$what (difficulty ${idDifficulty(e.id)}) -> $ok');
      expect(ok[2], isFalse, reason: '$ok');
      expect(ok[3], startsWith('pow:'), reason: '$ok');
    }

    // Unmined: difficulty almost surely < 12; if by chance it gave
    // >= 12 it still falls for lack of commitment. Both are pow:.
    await rejected(
      Event.create(ana, kind: 1, content: 'sin minar'),
      'sin minar',
    );
    // Really mined to 12 with commitment 4: got lucky, does not pass.
    await rejected(
      mineWith(ana, 12, (n) => ['nonce', '$n', '4']),
      'real >=12, compromiso 4',
    );
    // Commits 20 but only mined to 12: did not meet the promise.
    await rejected(
      mineWith(ana, 12, (n) => ['nonce', '$n', '20']),
      'real >=12, compromiso 20',
    );
    // Without commitment and with invalid commitment.
    await rejected(mineWith(ana, 12, (n) => ['nonce', '$n']), 'sin compromiso');
    await rejected(
      mineWith(ana, 12, (n) => ['nonce', '$n', 'x']),
      'compromiso inválido',
    );
    expect(r.store.totalCount, 0);

    // Honestly mined to 12 with commitment 12: gets in and is stored.
    final mined = minePow(ana, kind: 1, content: 'minado', difficulty: 12);
    print(
      'mined id=${mined.id} difficulty=${idDifficulty(mined.id)} '
      'tags=${mined.tags}',
    );
    expect(idDifficulty(mined.id), greaterThanOrEqualTo(12));
    expect(committedDifficulty(mined), 12);
    final ok = await publish(c, mined);
    print('mined -> $ok');
    expect(ok[2], isTrue, reason: '$ok');
    expect(r.store.totalCount, 1);

    final info = await r.info11();
    expect((info['limitation'] as Map)['min_pow_difficulty'], 12);
  });
}
