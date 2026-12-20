/// NIP-65 test over WebSocket: spec 10002 list live
/// (r without marker = read+write, write and read), edit
/// replacing by author, another author coexists, served by
/// author and #r. Rejections without storing or clobbering the valid one: without
/// r, non-ws(s) r, unknown marker, repeated relay
/// (also disguised with trailing slash), non-empty content.
/// NIP-11 declares 65 and 66.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-65: 10002 list live, replacement and rejections', () async {
    final rt = await start();
    addTearDown(rt.close);
    final alice = NostrKeys.generate();
    final other = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final c = await rt.connect();
    final reader = await rt.connect();
    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [10002]
      }
    ]);
    expect((await reader.next())[0], 'EOSE');

    Event list(NostrKeys who, List<List<String>> tags,
            {int ts = 0, String content = ''}) =>
        Event.create(who,
            kind: 10002, content: content, tags: tags, createdAt: now + ts);

    final valid = list(alice, [
      ['r', 'wss://alicerelay.ejemplo.com'],
      ['r', 'wss://expensive.ejemplo.com', 'write'],
      ['r', 'wss://nostr.ejemplo.com', 'read'],
    ]);
    expect((await publish(c, valid))[2], isTrue);
    final liveReceived = await reader.next();
    expect(liveReceived[0], 'EVENT');
    expect(liveReceived[2]['id'], valid.id);

    // Edit replaces; the old one does not clobber.
    final v2 = list(
        alice,
        [
          ['r', 'wss://nuevo.ejemplo.com'],
        ],
        ts: 10);
    expect((await publish(c, v2))[2], isTrue);
    expect((await reader.next())[2]['id'], v2.id);
    expect(
        (await publish(
            c,
            list(
                alice,
                [
                  ['r', 'wss://viejo.ejemplo.com']
                ],
                ts: 5)))[2],
        isTrue);
    final fromOther = list(
        other,
        [
          ['r', 'wss://nuevo.ejemplo.com', 'read'],
        ],
        ts: 11);
    expect((await publish(c, fromOther))[2], isTrue);
    expect((await reader.next())[2]['id'], fromOther.id);
    reader.send(['CLOSE', 'vivo']);

    final request = await reqUntilEose(c, 'q', {
      'kinds': [10002],
      'authors': [alice.publicKey],
    });
    expect(request.events.single['id'], v2.id);
    final byR = await reqUntilEose(c, 'qr', {
      '#r': ['wss://nuevo.ejemplo.com']
    });
    expect(byR.events.map((e) => e['id']).toSet(), {v2.id, fromOther.id});

    final rejections = <Event>[
      list(alice, [], ts: 20),
      list(
          alice,
          [
            ['r', 'https://ejemplo.com']
          ],
          ts: 21),
      list(
          alice,
          [
            ['r', 'wss://ejemplo.com', 'ambos']
          ],
          ts: 22),
      list(
          alice,
          [
            ['r', 'wss://ejemplo.com'],
            ['r', 'wss://ejemplo.com/', 'read'],
          ],
          ts: 23),
      list(
          alice,
          [
            ['r', 'wss://ejemplo.com']
          ],
          ts: 24,
          content: 'hola'),
      list(
          alice,
          [
            ['r']
          ],
          ts: 25),
    ];
    for (final bad in rejections) {
      final ok = await publish(c, bad);
      expect(ok[2], isFalse, reason: '${bad.tags} ${bad.content}');
      expect(ok[3], contains('NIP-65'));
    }
    final continues = await reqUntilEose(c, 'q2', {
      'kinds': [10002],
      'authors': [alice.publicKey],
    });
    expect(continues.events.single['id'], v2.id);

    final info = await rt.info11();
    expect(info['supported_nips'], containsAll([65, 66]));
  });
}
