// NIP-10 notes and threads test over WebSocket: kind 1 root,
// direct reply with `e` marked root + author `p`,
// nested reply with `e` root/reply and `p` of those involved,
// quote with `q` tag. REQ with ids+#e brings the whole thread,
// REQ authors/kinds and `#q` filter, and the nested one arrives live
// through an open `#e` subscription. NIP-11 declares 10.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-10: kind 1 thread root/reply, q quote, live', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cCarla = await rt.connect();
    final reader = await rt.connect();

    // Root: kind 1 without e tags.
    final root = Event.create(
      ana,
      kind: 1,
      content: 'hilo: mate amargo o dulce?',
      createdAt: now,
    );
    expect((await publish(cAna, root))[2], isTrue);

    // Direct reply to the root: a single e marked root (NIP-10
    // spec) with referenced author pubkey, Ana's p.
    final response = Event.create(
      beto,
      kind: 1,
      content: 'amargo, obvio',
      tags: [
        ['e', root.id, '', 'root', ana.publicKey],
        ['p', ana.publicKey],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cBeto, response))[2], isTrue);

    // Reader subscribes to the thread by #e: history + stays alive.
    reader.send([
      'REQ',
      'hilo',
      {
        'kinds': [1],
        '#e': [root.id],
      },
    ]);
    final history = <Map<String, dynamic>>[];
    while (true) {
      final m = await reader.next();
      if (m[0] == 'EOSE') break;
      expect(m[0], 'EVENT');
      expect(m[1], 'hilo');
      history.add((m[2] as Map).cast<String, dynamic>());
    }
    expect(history.map((e) => e['id']), [response.id]);
    print(
      '#e history before nesting: '
      '${history.map((e) => e['content']).toList()}',
    );

    // Carla's nested reply to Beto: e root + e reply, p of
    // Ana and Beto (thread participants).
    final nested = Event.create(
      carla,
      kind: 1,
      content: 'amargo y con yuyos',
      tags: [
        ['e', root.id, '', 'root', ana.publicKey],
        ['e', response.id, '', 'reply', beto.publicKey],
        ['p', ana.publicKey],
        ['p', beto.publicKey],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cCarla, nested))[2], isTrue);

    // Live through the open #e subscription.
    final live = await reader.next();
    print('live by #e: ${live[0]} ${live[1]} ${live[2]['content']}');
    expect(live[0], 'EVENT');
    expect(live[1], 'hilo');
    expect(live[2]['id'], nested.id);
    reader.send(['CLOSE', 'hilo']);

    // q quote: Ana quotes Beto's reply, Beto's p.
    final quote = Event.create(
      ana,
      kind: 1,
      content: 'esto: nostr:nevent1ejemplo',
      tags: [
        ['q', response.id, '', beto.publicKey],
        ['p', beto.publicKey],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cAna, quote))[2], isTrue);

    // Whole thread: root ids OR root #e (the root carries
    // no e tag; that is how a NIP-10 client asks).
    reader.send([
      'REQ',
      'hilo-completo',
      {
        'ids': [root.id],
      },
      {
        'kinds': [1],
        '#e': [root.id],
      },
    ]);
    final thread = <Map<String, dynamic>>[];
    while (true) {
      final m = await reader.next();
      if (m[0] == 'EOSE') break;
      expect(m[0], 'EVENT');
      expect(m[1], 'hilo-completo');
      thread.add((m[2] as Map).cast<String, dynamic>());
    }
    reader.send(['CLOSE', 'hilo-completo']);
    print(
      'whole thread ids+#e: '
      '${thread.map((e) => e['content']).toList()}',
    );
    expect(thread.map((e) => e['id']).toSet(), {
      root.id,
      response.id,
      nested.id,
    });

    // Tags preserved as is: root/reply markers and p.
    final byId = {for (final e in thread) e['id'] as String: e};
    expect(byId[response.id]!['tags'], [
      ['e', root.id, '', 'root', ana.publicKey],
      ['p', ana.publicKey],
    ]);
    expect(byId[nested.id]!['tags'], [
      ['e', root.id, '', 'root', ana.publicKey],
      ['e', response.id, '', 'reply', beto.publicKey],
      ['p', ana.publicKey],
      ['p', beto.publicKey],
    ]);

    // REQ authors/kinds: only Beto's notes.
    var r = await reqUntilEose(reader, 'q-beto', {
      'authors': [beto.publicKey],
      'kinds': [1],
    });
    expect(r.events.map((e) => e['id']), [response.id]);

    // REQ #q: who quoted Beto's reply.
    r = await reqUntilEose(reader, 'q-cita', {
      'kinds': [1],
      '#q': [response.id],
    });
    print('quote #q: ${r.events.map((e) => e['content']).toList()}');
    expect(r.events.map((e) => e['id']), [quote.id]);
    expect(r.events.single['tags'], [
      ['q', response.id, '', beto.publicKey],
      ['p', beto.publicKey],
    ]);

    // REQ #p: notes involving Beto (nested + quote).
    r = await reqUntilEose(reader, 'q-p', {
      'kinds': [1],
      '#p': [beto.publicKey],
    });
    expect(r.events.map((e) => e['id']).toSet(), {nested.id, quote.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(10));
  });
}
