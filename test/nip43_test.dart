// NIP-43: invite 28935, join 28934 with claim, join event 8000 and list
// 13534 signed by self with - tag, leave 28936 and leave event 8001.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-43 join/leave with claim', () async {
    final t = await start();
    final me = NostrKeys.generate();
    final cli = await t.connect();
    await authenticate(cli, me);

    // Invalid claim: restricted.
    var join = Event.create(
      me,
      kind: 28934,
      content: '',
      tags: [
        ['-'],
        ['claim', 'no-existe'],
      ],
    );
    var ok = await publish(cli, join);
    expect(ok[2], isFalse);
    expect(ok[3] as String, startsWith('restricted:'));

    // Asking invitation 28935: claim signed by the relay.
    final inv = await reqUntilEose(cli, 'inv', {
      'kinds': [28935],
    });
    expect(inv.events, hasLength(1));
    final eventInv = inv.events.single;
    expect(eventInv['pubkey'], t.identity.publicKey);
    final tags = (eventInv['tags'] as List).cast<List>();
    expect(tags.any((x) => x[0] == '-'), isTrue);
    final claim = tags.firstWhere((x) => x[0] == 'claim')[1] as String;

    join = Event.create(
      me,
      kind: 28934,
      content: '',
      tags: [
        ['-'],
        ['claim', claim],
      ],
    );
    ok = await publish(cli, join);
    expect(ok[2], isTrue, reason: '$ok');

    // Join event 8000 and list 13534 from self, with member me.
    var r = await reqUntilEose(cli, 'alta', {
      'kinds': [8000],
    });
    expect(r.events.single['pubkey'], t.identity.publicKey);
    r = await reqUntilEose(cli, 'lista', {
      'kinds': [13534],
    });
    final members = (r.events.single['tags'] as List).cast<List>();
    expect(
      members.any((x) => x[0] == 'member' && x[1] == me.publicKey),
      isTrue,
    );

    // Join again: duplicate OK.
    ok = await publish(
      cli,
      Event.create(
        me,
        kind: 28934,
        content: '',
        tags: [
          ['-'],
          ['claim', claim],
        ],
      ),
    );
    expect(ok[2], isTrue);
    expect(ok[3] as String, startsWith('duplicate:'));

    // Leave: leave event 8001 and list without me.
    ok = await publish(
      cli,
      Event.create(
        me,
        kind: 28936,
        content: '',
        tags: [
          ['-'],
        ],
      ),
    );
    expect(ok[2], isTrue);
    r = await reqUntilEose(cli, 'baja', {
      'kinds': [8001],
    });
    expect(r.events, hasLength(1));
    r = await reqUntilEose(cli, 'lista2', {
      'kinds': [13534],
    });
    final members2 = (r.events.single['tags'] as List).cast<List>();
    expect(
      members2.any((x) => x[0] == 'member' && x[1] == me.publicKey),
      isFalse,
    );
    expect((await t.info11())['supported_nips'], contains(43));
    expect((await t.info11())['self'], t.identity.publicKey);
    await t.close();
  });
}
