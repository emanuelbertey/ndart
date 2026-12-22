// NIP-67: EOSE with more/auth hint; complete goes EOSE with 2
// elements (without finish, strict NIP-01 parsers); auth
// requires AUTH before.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-67 complete without hint and more', () async {
    final t = await start();
    final me = NostrKeys.generate();
    final cli = await t.connect();
    for (var i = 0; i < 3; i++) {
      await publish(cli, Event.create(me, kind: 1, content: 'n$i'));
    }
    var r = await reqUntilEose(cli, 'a', {
      'kinds': [1],
    });
    expect(r.events, hasLength(3));
    expect(
      r.eose,
      hasLength(2),
      reason: 'complete: NIP-01 EOSE with 2 elements',
    );
    r = await reqUntilEose(cli, 'b', {
      'kinds': [1],
      'limit': 2,
    });
    expect(r.events, hasLength(2));
    expect(r.eose[2], contains('more'));
    expect((await t.info11())['supported_nips'], contains(67));
    await t.close();
  });

  test('NIP-67 mixed public+private: auth with AUTH before EOSE', () async {
    final t = await start();
    final ana = NostrKeys.generate();
    final wrapper = NostrKeys.generate();
    final cli = await t.connect();
    await publish(
      cli,
      Event.create(
        wrapper,
        kind: 1059,
        content:
            'AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        tags: [
          ['p', ana.publicKey],
        ],
      ),
    );
    // Anonymous mixed filter: sees the public, not the 1059, EOSE
    // carries auth and the AUTH arrived before (asking skips it, here we
    // check it raw).
    cli.send([
      'REQ',
      's',
      {
        'kinds': [1, 1059],
      },
    ]);
    final m1 = await cli.next();
    expect(m1[0], 'AUTH');
    final m2 = await cli.next();
    expect(m2[0], 'EOSE');
    expect(m2[2], contains('auth'));
    await t.close();
  });

  test('NIP-67 kinds[1] with stored wraps does not ask AUTH', () async {
    // Speed regression: the auth hint was computed on every
    // anonymous REQ gathering all 1059 recipients; a
    // filter that cannot match 1059 must not trigger it.
    final t = await start();
    final ana = NostrKeys.generate();
    final wrapper = NostrKeys.generate();
    final cli = await t.connect();
    await publish(
      cli,
      Event.create(
        wrapper,
        kind: 1059,
        content:
            'AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        tags: [
          ['p', ana.publicKey],
        ],
      ),
    );
    cli.send([
      'REQ',
      's',
      {
        'kinds': [1],
      },
    ]);
    final m = await cli.next();
    expect(m[0], 'EOSE');
    expect(m, hasLength(2));
    await t.close();
  });

  test('NIP-67 broad anonymous without AUTH challenge or auth hint', () async {
    // nostr.watch audit regression: a broad REQ ({limit:1})
    // received AUTH + EOSE auth for the stored 1059s and the
    // tool classified the relay as auth-required,
    // skipping the rest of the suites. Public stuff is served in
    // silence; the auth hint is optional in NIP-67.
    final t = await start();
    final ana = NostrKeys.generate();
    final wrapper = NostrKeys.generate();
    final cli = await t.connect();
    await publish(
      cli,
      Event.create(
        wrapper,
        kind: 1059,
        content:
            'AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        tags: [
          ['p', ana.publicKey],
        ],
      ),
    );
    await publish(cli, Event.create(ana, kind: 1, content: 'publica'));
    cli.send([
      'REQ',
      's',
      {'limit': 1},
    ]);
    final m1 = await cli.next();
    expect(m1[0], 'EVENT', reason: 'no previous AUTH in broad REQ');
    final m2 = await cli.next();
    expect(m2[0], 'EOSE');
    expect(m2.length < 3 || !(m2[2] as List).contains('auth'), isTrue);
    await t.close();
  });
}
