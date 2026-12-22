// NIP-62 vanish: deletes author + directed 1059, anti-rebroadcast,
// foreign vanish does not apply, own URL does, without relay tag invalid.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-62 ALL_RELAYS', () async {
    final t = await start(publicUrl: 'ws://127.0.0.1:7777');
    final me = NostrKeys.generate();
    final other = NostrKeys.generate();
    final cli = await t.connect();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    final note = Event.create(me, kind: 1, content: 'borrame');
    expect((await publish(cli, note))[2], isTrue);
    final noteOther = Event.create(other, kind: 1, content: 'quedate');
    expect((await publish(cli, noteOther))[2], isTrue);
    final wrap = Event.create(
      other,
      kind: 1059,
      content:
          'AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
      tags: [
        ['p', me.publicKey],
      ],
    );
    expect((await publish(cli, wrap))[2], isTrue);

    // Vanish for another relay: does not delete here.
    final foreign = Event.create(
      me,
      kind: 62,
      content: '',
      createdAt: now,
      tags: [
        ['relay', 'wss://otro.example'],
      ],
    );
    expect((await publish(cli, foreign))[2], isTrue);
    var r = await reqUntilEose(cli, 'a', {
      'authors': [me.publicKey],
      'kinds': [1],
    });
    expect(r.events, hasLength(1));

    final vanish = Event.create(
      me,
      kind: 62,
      content: '',
      createdAt: now + 10,
      tags: [
        ['relay', 'ALL_RELAYS'],
      ],
    );
    expect((await publish(cli, vanish))[2], isTrue);
    r = await reqUntilEose(cli, 'b', {
      'kinds': [1],
    });
    expect(r.events.map((e) => e['id']), [noteOther.id]);
    r = await reqUntilEose(cli, 'c', {
      'kinds': [1059],
    });
    expect(r.events, isEmpty);

    final re = await publish(cli, note);
    expect(re[2], isFalse);
    expect(re[3] as String, startsWith('blocked:'));

    final fresh = Event.create(
      me,
      kind: 1,
      content: 'volví',
      createdAt: now + 100,
    );
    expect((await publish(cli, fresh))[2], isTrue);

    final withoutTag = Event.create(other, kind: 62, content: '');
    expect((await publish(cli, withoutTag))[2], isFalse);
    expect((await t.info11())['supported_nips'], contains(62));
    await t.close();
  });

  test('NIP-62 by own URL', () async {
    final t = await start(publicUrl: 'ws://127.0.0.1:7777');
    final me = NostrKeys.generate();
    final cli = await t.connect();
    expect(
      (await publish(cli, Event.create(me, kind: 1, content: 'x')))[2],
      isTrue,
    );
    final v = Event.create(
      me,
      kind: 62,
      content: '',
      tags: [
        ['relay', 'ws://127.0.0.1:7777'],
      ],
    );
    expect((await publish(cli, v))[2], isTrue);
    final r = await reqUntilEose(cli, 'a', {
      'kinds': [1],
    });
    expect(r.events, isEmpty);
    await t.close();
  });
}
