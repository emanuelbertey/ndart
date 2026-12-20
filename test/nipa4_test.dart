/// NIP-A4 test over WebSocket: public messages kind 24.
/// To one recipient with relay hint and to several without hint,
/// live and by REQ `#p` (notifications screen),
/// with `q` quote to a note, with future NIP-40 expiration
/// and kind 7 reaction with `k=24` (the spec requires it).
/// Rejections without storing: empty/blank content, without `p`,
/// non-hex64 / uppercase / repeated `p`, hint that is not
/// ws(s) or with credentials, `p` tag with extra
/// elements, and `e` tag (no threads). A kind 1 note with `e`
/// still gets in: the prohibition is only for 24.
/// NIP-11 declares A4 in extensions (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-A4: public messages kind 24', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final reader = await rt.connect();
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [24, 7, 1]
      }
    ]);
    expect((await reader.next())[0], 'EOSE');

    Future<Event> liveReceived(Event ev, dynamic conn) async {
      expect((await publish(conn, ev))[2], isTrue);
      final m = await reader.next();
      expect(m[0], 'EVENT');
      expect(m[2]['id'], ev.id);
      return ev;
    }

    // Spec shape: one recipient with relay hint.
    final notice = await liveReceived(
        Event.create(ana,
            kind: 24,
            content: 'Beto, te dejé el libro en la puerta.',
            tags: [
              ['p', beto.publicKey, 'wss://relay.example'],
            ],
            createdAt: now),
        cAna);

    // Several recipients, without hint, with expiration
    // recommended by the spec (NIP-40, future).
    final group = await liveReceived(
        Event.create(ana,
            kind: 24,
            content: 'Mañana a las 10 en la plaza.',
            tags: [
              ['p', beto.publicKey],
              ['p', carla.publicKey],
              ['expiration', '${now + 86400}'],
            ],
            createdAt: now + 1),
        cAna);

    // Quote with q to a kind 1 note (NIP-18/A4).
    final note = await liveReceived(
        Event.create(beto,
            kind: 1,
            content: 'Publiqué el horario nuevo.',
            tags: [],
            createdAt: now + 2),
        cBeto);
    final quote = await liveReceived(
        Event.create(ana,
            kind: 24,
            content: 'Carla, mirá esto: nostr:nevent1…',
            tags: [
              ['p', carla.publicKey],
              ['q', note.id, 'wss://relay.example', beto.publicKey],
            ],
            createdAt: now + 3),
        cAna);

    // Reaction to the notice with k=24, as the spec asks.
    final reaction = await liveReceived(
        Event.create(beto,
            kind: 7,
            content: '+',
            tags: [
              ['e', notice.id],
              ['p', ana.publicKey],
              ['k', '24'],
            ],
            createdAt: now + 4),
        cBeto);
    reader.send(['CLOSE', 'vivo']);

    // Beto and Carla notifications by #p.
    var r = await reqUntilEose(reader, 'para-beto', {
      'kinds': [24],
      '#p': [beto.publicKey]
    });
    expect(r.events.map((e) => e['id']).toSet(), {notice.id, group.id});
    r = await reqUntilEose(reader, 'para-carla', {
      'kinds': [24],
      '#p': [carla.publicKey]
    });
    expect(r.events.map((e) => e['id']).toSet(), {group.id, quote.id});

    final invalid = <(String, Event)>[];
    var t = now + 10;
    void bad(String name, List<List<String>> tags,
        {String content = 'hola'}) {
      invalid.add((
        name,
        Event.create(ana,
            kind: 24, content: content, tags: tags, createdAt: t++)
      ));
    }

    bad(
        'content vacío',
        [
          ['p', beto.publicKey]
        ],
        content: '');
    bad(
        'content blanco',
        [
          ['p', beto.publicKey]
        ],
        content: '   \n ');
    bad('without p', [
      ['t', 'aviso']
    ]);
    bad('p not hex64', [
      ['p', 'beto']
    ]);
    bad('p in uppercase', [
      ['p', beto.publicKey.toUpperCase()]
    ]);
    bad('p repetido', [
      ['p', beto.publicKey],
      ['p', beto.publicKey, 'wss://relay.example'],
    ]);
    bad('hint https', [
      ['p', beto.publicKey, 'https://relay.example']
    ]);
    bad('hint with credentials', [
      ['p', beto.publicKey, 'wss://ana:secreto@relay.example']
    ]);
    bad('p with extra elements', [
      ['p', beto.publicKey, 'wss://relay.example', 'extra']
    ]);
    bad('tag e (hilo)', [
      ['p', beto.publicKey],
      ['e', note.id],
    ]);

    for (final (name, ev) in invalid) {
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-A4'), reason: name);
      print('  rejection $name: ${ok[3]}');
    }

    // The e prohibition is for 24, not for the note.
    final response = Event.create(ana,
        kind: 1,
        content: 'Respuesta normal con e.',
        tags: [
          ['e', note.id, '', 'reply'],
          ['p', beto.publicKey],
        ],
        createdAt: now + 30);
    expect((await publish(cAna, response))[2], isTrue);

    // Only the valid 24s remained.
    r = await reqUntilEose(reader, 'todos', {
      'kinds': [24]
    });
    expect(
        r.events.map((e) => e['id']).toSet(), {notice.id, group.id, quote.id});
    r = await reqUntilEose(reader, 'reacciones', {
      'kinds': [7],
      '#k': ['24']
    });
    expect(r.events.map((e) => e['id']), [reaction.id]);

    final info = await rt.info11();
    print('supported_nip_extensions: '
        '${info['supported_nip_extensions']}');
    expect(info['supported_nip_extensions'], contains('A4'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
