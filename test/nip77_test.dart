// NIP-77 over WS: NEG-OPEN/NEG-MSG reconciles real have/need,
// NEG-ERR on invalid filter and 1059 without auth, NEG-CLOSE frees.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/negentropy.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-77 have/need reconciliation against the relay', () async {
    final t = await start();
    final me = NostrKeys.generate();
    final cli = await t.connect();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final inRelay = <Event>[];
    for (var i = 0; i < 30; i++) {
      final e = Event.create(
        me,
        kind: 1,
        content: 'relay $i',
        createdAt: now - 1000 + i * 10,
      );
      inRelay.add(e);
      expect((await publish(cli, e))[2], isTrue);
    }
    // Client: has 20 of those + 5 the relay does not have.
    final onlyClient = [
      for (var i = 0; i < 5; i++)
        Event.create(
          me,
          kind: 1,
          content: 'cliente $i',
          createdAt: now - 500 + i * 10,
        ),
    ];
    final mine = [...inRelay.take(20), ...onlyClient];
    final neg = Negentropy([
      for (final e in mine) NegentropyRecord.hex(e.createdAt, e.id),
    ]);
    cli.send([
      'NEG-OPEN',
      'sync1',
      {
        'kinds': [1],
      },
      bytesToHex(neg.initiate()),
    ]);
    final have = <String>{};
    final need = <String>{};
    var rounds = 0;
    while (rounds++ < 20) {
      final m = await cli.next();
      expect(m[0], 'NEG-MSG', reason: '$m');
      final r = neg.reconcile(hexToBytes(m[2] as String));
      have.addAll(r.have.map(bytesToHex));
      need.addAll(r.need.map(bytesToHex));
      if (r.reply == null) break;
      cli.send(['NEG-MSG', 'sync1', bytesToHex(r.reply!)]);
      // All-Skip response = resolved ranges: the relay does not
      // answer anything else, no need to wait for it.
      if (Negentropy([]).reconcile(r.reply!).reply == null) break;
    }
    expect(have, onlyClient.map((e) => e.id).toSet());
    expect(need, inRelay.skip(20).map((e) => e.id).toSet());
    cli.send(['NEG-CLOSE', 'sync1']);
    // After CLOSE, NEG-MSG gives NEG-ERR closed.
    cli.send(['NEG-MSG', 'sync1', '61']);
    var m = await cli.next();
    expect(m[0], 'NEG-ERR');
    expect(m[2] as String, startsWith('closed:'));

    // Invalid filter and 1059 without auth: NEG-ERR.
    cli.send([
      'NEG-OPEN',
      'malo',
      {
        'kinds': ['x'],
      },
      '61',
    ]);
    m = await cli.next();
    expect(m[0], 'NEG-ERR');
    cli.send([
      'NEG-OPEN',
      'dm',
      {
        'kinds': [1059],
      },
      '61',
    ]);
    m = await cli.next();
    expect(m[0], 'AUTH');
    m = await cli.next();
    expect(m[0], 'NEG-ERR');
    expect(m[2] as String, startsWith('auth-required:'));
    await t.close();
  });
}
