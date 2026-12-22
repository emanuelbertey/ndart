// NIP-43 invitation minting cap (28935): one live
// per connection and a global ceiling of pending claims. Before, every
// anonymous REQ created a claims row and signed on the main
// thread (banco/bench_invitaciones.py: 500 distinct claims
// in 0.83 s with 20 connections).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';
import 'ws_client.dart';

/// REQ kinds[28935]: returns (claim, notices) until EOSE.
Future<(String?, List<String>)> requestInvitation(WsClient c, String id) async {
  c.send([
    'REQ',
    id,
    {
      'kinds': [28935],
    },
  ]);
  String? claim;
  final notices = <String>[];
  while (true) {
    final m = await c.next();
    if (m[0] == 'EVENT') {
      final tags = ((m[2] as Map)['tags'] as List).cast<List>();
      claim = tags.firstWhere((t) => t[0] == 'claim')[1] as String;
    } else if (m[0] == 'NOTICE') {
      notices.add(m[1] as String);
    } else if (m[0] == 'EOSE') {
      c.send(['CLOSE', id]);
      return (claim, notices);
    }
  }
}

void main() {
  test('invitation 28935: reuse per connection and global ceiling', () async {
    final t = await start(pendingClaimsCap: 2);
    final management = t.relay.session.management;

    // Repeating the REQ on the same connection reuses the same claim:
    // a single claims row.
    final a = await t.connect();
    final (claimA, _) = await requestInvitation(a, 'i1');
    expect(claimA, isNotNull);
    for (var i = 2; i <= 3; i++) {
      final (other, _) = await requestInvitation(a, 'i$i');
      expect(other, claimA);
    }
    expect(management.claimCount(), 1);

    // Another connection mints its own; that reaches the ceiling (2).
    final b = await t.connect();
    final (claimB, _) = await requestInvitation(b, 'i1');
    expect(claimB, isNotNull);
    expect(claimB, isNot(claimA));
    expect(management.claimCount(), 2);

    // A third no longer mints: NOTICE rate-limited, no new row.
    final c = await t.connect();
    final (claimC, notices) = await requestInvitation(c, 'i1');
    expect(claimC, isNull);
    expect(notices.single, startsWith('rate-limited:'));
    expect(management.claimCount(), 2);

    // When a claim is used in a join, the same connection can
    // mint a new invitation (the previous one is no longer valid).
    final me = NostrKeys.generate();
    await authenticate(a, me); // the 28934 carries tag `-` (NIP-70)
    final ok = await publish(
      a,
      Event.create(
        me,
        kind: 28934,
        content: '',
        tags: [
          ['-'],
          ['claim', claimA!],
        ],
      ),
    );
    expect(ok[2], isTrue, reason: '$ok');
    expect(management.claimCount(), 1);
    final (claimA2, _) = await requestInvitation(a, 'i4');
    expect(claimA2, isNotNull);
    expect(claimA2, isNot(claimA));
    expect(management.claimCount(), 2);

    await t.close();
  });
}
