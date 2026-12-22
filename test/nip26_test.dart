// NIP-26 test over WebSocket: kind 1 note signed by the
// delegate with valid `delegation` tag (delegator token
// over sha256 of the delegation string, kind + created_at
// window conditions) live and by REQ as is;
// delegation with several `kind=` accepts any of them;
// without tag gets in as always. Rejections without storing: token
// from another delegate, conditions changed after signing,
// kind outside conditions, created_at at the bound or outside
// the window, unsupported condition, without conditions,
// duplicate / short tag / with non-hex pubkey or token.
// NIP-11 declares 26 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/delegation.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-26: delegated signature with delegation tag', () async {
    final rt = await start();
    addTearDown(rt.close);
    final delegator = NostrKeys.generate();
    final delegate = NostrKeys.generate();
    final other = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cDelegate = await rt.connect();
    final cReader = await rt.connect();

    cReader.send([
      'REQ',
      'vivo',
      {
        'kinds': [1],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // Spec example: kind=1 in a 30-day window.
    final conditions =
        'kind=1&created_at>${now - 60}&created_at<${now + 2592000}';
    final delegated = Event.create(
      delegate,
      kind: 1,
      content: 'hola de parte del delegante',
      tags: [delegationTag(delegator, delegate.publicKey, conditions)],
      createdAt: now,
    );
    expect((await publish(cDelegate, delegated))[2], isTrue);
    var m = await cReader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], delegated.id);
    expect(m[2]['pubkey'], delegate.publicKey);
    expect(m[2]['tags'], contains(equals(delegated.tags[0])));

    // Several kind= in the same delegation: any is valid.
    final multi = Event.create(
      delegate,
      kind: 1,
      content: 'kind entre varios',
      tags: [
        delegationTag(
          delegator,
          delegate.publicKey,
          'kind=0&kind=1&created_at>${now - 60}',
        ),
      ],
      createdAt: now + 1,
    );
    expect((await publish(cDelegate, multi))[2], isTrue);
    m = await cReader.next();
    expect(m[2]['id'], multi.id);

    // Without tag gets in as always, with no delegation to validate.
    final own = Event.create(
      delegate,
      kind: 1,
      content: 'nota propia',
      createdAt: now + 2,
    );
    expect((await publish(cDelegate, own))[2], isTrue);
    m = await cReader.next();
    expect(m[2]['id'], own.id);
    cReader.send(['CLOSE', 'vivo']);
    print('live: delegated, multi-kind and own');

    final r = await reqUntilEose(cReader, 'q1', {
      'kinds': [1],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      delegated.id,
      multi.id,
      own.id,
    });
    final served = r.events.firstWhere((e) => e['id'] == delegated.id);
    expect(served['tags'], contains(equals(delegated.tags[0])));

    final tokenGood = delegationTag(delegator, delegate.publicKey, conditions);
    final invalid = <(String, List<List<String>>, int)>[
      // Token signed for another delegate, used by this one.
      (
        'token de otro delegado',
        [delegationTag(delegator, other.publicKey, conditions)],
        now + 10,
      ),
      // Conditions stretched after signing the token.
      (
        'condiciones cambiadas',
        [
          [
            'delegation',
            delegator.publicKey,
            'kind=1&created_at>${now - 60}&created_at<${now + 9999999}',
            tokenGood[3],
          ],
        ],
        now + 11,
      ),
      // Event kind outside what was delegated (valid token).
      (
        'kind fuera de condiciones',
        [
          delegationTag(
            delegator,
            delegate.publicKey,
            'kind=0&created_at>${now - 60}',
          ),
        ],
        now + 12,
      ),
      // created_at equal to the bound: bounds are strict.
      (
        'created_at en la cota',
        [
          delegationTag(
            delegator,
            delegate.publicKey,
            'kind=1&created_at>$now',
          ),
        ],
        now,
      ),
      (
        'created_at vencido',
        [
          delegationTag(
            delegator,
            delegate.publicKey,
            'kind=1&created_at<$now',
          ),
        ],
        now + 13,
      ),
      (
        'condición no soportada',
        [delegationTag(delegator, delegate.publicKey, 'kind=1&content=hola')],
        now + 14,
      ),
      (
        'sin condiciones',
        [delegationTag(delegator, delegate.publicKey, '')],
        now + 15,
      ),
      ('tag duplicado', [tokenGood, tokenGood], now + 16),
      (
        'tag corto',
        [
          ['delegation', delegator.publicKey, conditions],
        ],
        now + 17,
      ),
      (
        'pubkey delegante no hex',
        [
          ['delegation', 'zz', conditions, tokenGood[3]],
        ],
        now + 18,
      ),
      (
        'token no hex',
        [
          ['delegation', delegator.publicKey, conditions, 'zz'],
        ],
        now + 19,
      ),
    ];
    for (final (name, tags, created) in invalid) {
      final ev = Event.create(
        delegate,
        kind: 1,
        content: 'no debería entrar',
        tags: tags,
        createdAt: created,
      );
      final ok = await publish(cDelegate, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-26'), reason: name);
    }

    final r2 = await reqUntilEose(cReader, 'q2', {
      'kinds': [1],
    });
    expect(r2.events.map((e) => e['id']).toSet(), {
      delegated.id,
      multi.id,
      own.id,
    });
    print('rejections without storing: ${invalid.length}');

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(26));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });

  // The verified token is cached (bench_delegacion.py): the
  // same tag in another note gets in without re-verifying, but the
  // cache does not poison — same token with changed conditions
  // or for another delegate is still rejected, and a cached invalid
  // token does not cover the valid one.
  test('NIP-26: token cache does not change semantics', () {
    final delegator = NostrKeys.generate();
    final delegate = NostrKeys.generate();
    final other = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final tag = delegationTag(delegator, delegate.publicKey, 'kind=1');
    Event note(NostrKeys author, List<List<String>> tags, String text) =>
        Event.create(
          author,
          kind: 1,
          content: text,
          tags: tags,
          createdAt: now,
        );

    expect(invalidDelegationReason(note(delegate, [tag], 'una')), isNull);
    expect(invalidDelegationReason(note(delegate, [tag], 'otra')), isNull);
    // Conditions changed after signing: another digest, does not verify.
    final changed = [
      'delegation',
      delegator.publicKey,
      'kind=1&created_at>0',
      tag[3],
    ];
    expect(
      invalidDelegationReason(note(delegate, [changed], 'x')),
      contains('no verifica'),
    );
    // The same token presented by another delegate: does not verify.
    expect(
      invalidDelegationReason(note(other, [tag], 'x')),
      contains('no verifica'),
    );
    // And the valid one still gets in after the rejections.
    expect(invalidDelegationReason(note(delegate, [tag], 'tres')), isNull);
  });
}
