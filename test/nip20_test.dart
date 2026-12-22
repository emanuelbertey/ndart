// NIP-20 test over WebSocket: command results (today text
// in NIP-01, NIP-20 merged there, `final mandatory`).
// Every EVENT gets OK with 4 parameters: true with empty
// message or `duplicate:`, false with standardized machine prefix
// (`duplicate|pow|blocked|rate-limited|invalid|restricted|
// mute|error`, plus `auth-required` from NIP-42 and `unsupported`
// in CLOSED) followed by `: ` and human text. Rejected REQ
// gets CLOSED with the same format. NIP-11 declares 20.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

final _prefix = RegExp(
  r'^(duplicate|pow|blocked|rate-limited|invalid|restricted|'
  r'mute|error|auth-required|unsupported): .+',
);

void _okRejected(List<dynamic> ok, String id, String prefix) {
  expect(ok, hasLength(4), reason: '$ok');
  expect(ok[0], 'OK');
  expect(ok[1], id);
  expect(ok[2], isFalse, reason: '$ok');
  expect(ok[3], startsWith('$prefix: '), reason: '$ok');
  expect(_prefix.hasMatch(ok[3] as String), isTrue, reason: '$ok');
}

void main() {
  test('NIP-20: OK accepted, duplicate, invalid and malformed', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final c = await rt.connect();

    final note = Event.create(ana, kind: 1, content: 'hola nip20');
    expect(await publish(c, note), ['OK', note.id, true, '']);
    // Exact duplicate: true anyway, with duplicate: prefix.
    final dup = await publish(c, note);
    expect(dup[2], isTrue, reason: '$dup');
    expect(dup[3], startsWith('duplicate: '), reason: '$dup');

    // Signature that does not verify: false invalid:.
    final other = Event.create(ana, kind: 1, content: 'firma rota');
    final broken = other.toJson();
    final sig = broken['sig'] as String;
    broken['sig'] = (sig[0] == '0' ? '1' : '0') + sig.substring(1);
    c.send(['EVENT', broken]);
    _okRejected(await c.next(), other.id, 'invalid');

    // Malformed with id: OK false invalid: (not bare NOTICE).
    c.send([
      'EVENT',
      {'id': 'a' * 64, 'kind': 'uno'},
    ]);
    _okRejected(await c.next(), 'a' * 64, 'invalid');

    // Without id no OK is possible: NOTICE with error: prefix.
    c.send([
      'EVENT',
      {'kind': 1},
    ]);
    final notice = await c.next();
    expect(notice[0], 'NOTICE', reason: '$notice');
    expect(notice[1], startsWith('error: '), reason: '$notice');

    // Protected without auth: AUTH challenge and OK auth-required:.
    final protected = Event.create(
      ana,
      kind: 1,
      content: 'protegido',
      tags: [
        ['-'],
      ],
    );
    c.send(['EVENT', protected.toJson()]);
    final challenge = await c.next();
    expect(challenge[0], 'AUTH', reason: '$challenge');
    _okRejected(await c.next(), protected.id, 'auth-required');

    // Deletion by its author and re-published: false blocked:.
    final deleted = Event.create(
      ana,
      kind: 5,
      content: '',
      tags: [
        ['e', note.id],
      ],
    );
    expect((await publish(c, deleted))[2], isTrue);
    _okRejected(await publish(c, note), note.id, 'blocked');

    // Rejected REQ: CLOSED with prefix, not EOSE or silence.
    c.send([
      'REQ',
      'malo1',
      {
        '#xx': ['a'],
      },
    ]);
    final closed1 = await c.next();
    expect(closed1[0], 'CLOSED', reason: '$closed1');
    expect(closed1[1], 'malo1');
    expect(closed1[2], startsWith('unsupported: '), reason: '$closed1');
    c.send([
      'REQ',
      'malo2',
      {
        'kinds': ['uno'],
      },
    ]);
    final closed2 = await c.next();
    expect(closed2[0], 'CLOSED', reason: '$closed2');
    expect(closed2[2], startsWith('error: '), reason: '$closed2');

    final info = await rt.info11();
    expect(info['supported_nips'], contains(20));
  });

  test('NIP-20: without enough PoW, false pow:', () async {
    final rt = await start(minPowDifficulty: 8);
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final c = await rt.connect();
    // First hex digit non-zero => difficulty < 4 < 8, certain.
    var i = 0;
    Event note;
    do {
      note = Event.create(ana, kind: 1, content: 'sin pow ${i++}');
    } while (note.id.startsWith('0'));
    _okRejected(await publish(c, note), note.id, 'pow');
  });
}
