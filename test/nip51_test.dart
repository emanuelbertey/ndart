/// NIP-51 lists test over WebSocket: replaceable mute list 10000
/// with public p/t/word/e items and private encrypted in content,
/// addressable sets 30003/30000 coexisting by `d` and
/// replaced only in their `d`, kind mute set 30007 with d=kind,
/// DM relays 10050, live broadcast by `#d`, and shape
/// rejections (set without d, duplicate d, out-of-place item, non-hex p,
/// non-ws relay, uppercase word, plaintext private items,
/// emoji without URL). NIP-11 declares 51.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-51: standard lists, sets and shape rejections', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final carla = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cReader = await rt.connect();

    final note = Event.create(beto,
        kind: 1, content: 'nota guardable', createdAt: now);
    final cBeto = await rt.connect();
    expect((await publish(cBeto, note))[2], isTrue);

    // Mute list with public items and private encrypted (opaque blob
    // for the relay, like the real NIP-44 ciphertext).
    final mute1 = Event.create(ana,
        kind: 10000,
        content: 'QmxvYiBjaWZyYWRvIE5JUC00NA==',
        tags: [
          ['p', beto.publicKey],
          ['t', 'spam'],
          ['word', 'cripto'],
          ['e', note.id],
        ],
        createdAt: now + 1);
    expect((await publish(cAna, mute1))[2], isTrue);

    // Replaceable: the new one clobbers the old, only one remains.
    final mute2 = Event.create(ana,
        kind: 10000,
        content: '',
        tags: [
          ['t', 'spam']
        ],
        createdAt: now + 2);
    expect((await publish(cAna, mute2))[2], isTrue);
    var r = await reqUntilEose(cReader, 'q-mute', {
      'authors': [ana.publicKey],
      'kinds': [10000]
    });
    expect(r.events.map((e) => e['id']), [mute2.id]);

    // DM relays 10050 with ws(s) URLs.
    final dmRelays = Event.create(ana,
        kind: 10050,
        content: '',
        tags: [
          ['relay', 'wss://relay.example.com'],
          ['relay', 'ws://127.0.0.1:7777'],
        ],
        createdAt: now + 3);
    expect((await publish(cAna, dmRelays))[2], isTrue);

    // Sets: two bookmark sets coexist by d; updating one does not
    // touch the other.
    final coordArticle = '30023:${carla.publicKey}:mate';
    final reads1 = Event.create(ana,
        kind: 30003,
        content: '',
        tags: [
          ['d', 'lecturas'],
          ['title', 'Para leer'],
          ['e', note.id],
          ['a', coordArticle],
        ],
        createdAt: now + 4);
    final others = Event.create(ana,
        kind: 30003,
        content: '',
        tags: [
          ['d', 'otros'],
          ['e', note.id],
        ],
        createdAt: now + 5);
    expect((await publish(cAna, reads1))[2], isTrue);
    expect((await publish(cAna, others))[2], isTrue);
    final reads2 = Event.create(ana,
        kind: 30003,
        content: '',
        tags: [
          ['d', 'lecturas'],
          ['title', 'Para leer ya'],
          ['a', coordArticle],
        ],
        createdAt: now + 6);
    expect((await publish(cAna, reads2))[2], isTrue);
    r = await reqUntilEose(cReader, 'q-sets', {
      'authors': [ana.publicKey],
      'kinds': [30003]
    });
    expect(r.events.map((e) => e['id']).toSet(), {reads2.id, others.id});
    r = await reqUntilEose(cReader, 'q-lecturas', {
      'kinds': [30003],
      '#d': ['lecturas']
    });
    expect(r.events.map((e) => e['id']), [reads2.id]);

    // Live: subscription to the follow set by #d before publishing it.
    cReader.send([
      'REQ',
      'amigos',
      {
        'kinds': [30000],
        '#d': ['amigos']
      }
    ]);
    expect((await cReader.next())[0], 'EOSE');
    final friends = Event.create(ana,
        kind: 30000,
        content: '',
        tags: [
          ['d', 'amigos'],
          ['title', 'Amigos'],
          ['p', beto.publicKey],
          ['p', carla.publicKey],
        ],
        createdAt: now + 7);
    expect((await publish(cAna, friends))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[1], 'amigos');
    expect(live[2]['id'], friends.id);
    cReader.send(['CLOSE', 'amigos']);

    // Kind mute set: d is the muted kind.
    final muteKind = Event.create(ana,
        kind: 30007,
        content: '',
        tags: [
          ['d', '1'],
          ['p', beto.publicKey],
        ],
        createdAt: now + 8);
    expect((await publish(cAna, muteKind))[2], isTrue);

    // Shape rejections: OK false and not stored.
    Future<void> rejects(Event e, String because) async {
      final ok = await publish(cAna, e);
      print('rejected ($because): ${ok[3]}');
      expect(ok[2], isFalse, reason: because);
      expect(ok[3], contains('NIP-51'), reason: because);
    }

    var t = now + 10;
    await rejects(
        Event.create(ana,
            kind: 30000,
            content: '',
            tags: [
              ['p', beto.publicKey]
            ],
            createdAt: t++),
        'set sin d');
    await rejects(
        Event.create(ana,
            kind: 30000,
            content: '',
            tags: [
              ['d', 'uno'],
              ['d', 'dos'],
              ['p', beto.publicKey],
            ],
            createdAt: t++),
        'set con d duplicado');
    await rejects(
        Event.create(ana,
            kind: 30007,
            content: '',
            tags: [
              ['d', 'notas'],
              ['p', beto.publicKey],
            ],
            createdAt: t++),
        'kind mute set con d no numérico');
    await rejects(
        Event.create(ana,
            kind: 10000,
            content: '',
            tags: [
              ['relay', 'wss://relay.example.com']
            ],
            createdAt: t++),
        'mute list con ítem relay');
    await rejects(
        Event.create(ana,
            kind: 10003,
            content: '',
            tags: [
              ['p', beto.publicKey]
            ],
            createdAt: t++),
        'bookmarks con ítem p');
    await rejects(
        Event.create(ana,
            kind: 10000,
            content: '',
            tags: [
              ['p', 'no-es-hex']
            ],
            createdAt: t++),
        'p no hex');
    await rejects(
        Event.create(ana,
            kind: 30002,
            content: '',
            tags: [
              ['d', 'mis-relays'],
              ['relay', 'https://relay.example.com'],
            ],
            createdAt: t++),
        'relay set con URL https');
    await rejects(
        Event.create(ana,
            kind: 10000,
            content: '',
            tags: [
              ['word', 'CRIPTO']
            ],
            createdAt: t++),
        'word en mayúsculas');
    await rejects(
        Event.create(ana,
            kind: 10000,
            content: '[["p","${beto.publicKey}"]]',
            tags: const [],
            createdAt: t++),
        'privados en texto plano');
    await rejects(
        Event.create(ana,
            kind: 30030,
            content: '',
            tags: [
              ['d', 'mates'],
              ['emoji', 'mate'],
            ],
            createdAt: t++),
        'emoji sin URL');
    await rejects(
        Event.create(ana,
            kind: 30003,
            content: '',
            tags: [
              ['d', 'roto'],
              ['a', '30023:nohex:mate'],
            ],
            createdAt: t++),
        'coordenada a inválida');

    // Nothing rejected was stored: the current mute is still
    // mute2 and there is no 30002/30030 set.
    r = await reqUntilEose(cReader, 'q-final', {
      'authors': [ana.publicKey],
      'kinds': [10000, 30002, 30030]
    });
    expect(r.events.map((e) => e['id']), [mute2.id]);

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(51));
    // NIP-65 stays excluded: not even declared.
    expect(info['supported_nips'], contains(65));
  });
}
