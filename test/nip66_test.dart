/// NIP-66 test over WebSocket: spec 30166 discovery
/// live (d URL, n clearnet, N, R with !, g, l, t,
/// rtt-open) replacing by author+d, another monitor over
/// the same relay coexists, announcement 10166 (frequency, timeout
/// per check, c, g) replacing by author, served by
/// #d. Rejections without storing: 30166 without d/with two d/d non-
/// URL, non-numeric rtt, unknown n, non-numeric N, unknown
/// R, out-of-range k, broken g, non-JSON content;
/// 10166 without frequency, frequency 0, broken timeout, uppercase/
/// repeated c. NIP-11 declares 65 and 66.
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-66: 30166/10166 live, replacement and rejections', () async {
    final rt = await start();
    addTearDown(rt.close);
    final monitor = NostrKeys.generate();
    final other = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final c = await rt.connect();
    final reader = await rt.connect();
    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [30166, 10166]
      }
    ]);
    expect((await reader.next())[0], 'EOSE');

    Event discovery(NostrKeys who, List<List<String>> tags,
            {int ts = 0, String content = ''}) =>
        Event.create(who,
            kind: 30166, content: content, tags: tags, createdAt: now + ts);
    List<List<String>> tagsSpec(String rtt) => [
          ['d', 'wss://some.ejemplo.com/'],
          ['n', 'clearnet'],
          ['N', '40'],
          ['N', '33'],
          ['R', '!payment'],
          ['R', 'auth'],
          ['g', 'ww8p1r4t8'],
          ['l', 'en', 'ISO-639-1'],
          ['t', 'nsfw'],
          ['rtt-open', rtt],
          ['rtt-read', '120'],
          ['k', '1'],
          ['k', '!4'],
          ['T', 'PrivateInbox'],
        ];

    final valid = discovery(monitor, tagsSpec('234'),
        content: jsonEncode({
          'name': 'some',
          'supported_nips': [1, 40]
        }));
    expect((await publish(c, valid))[2], isTrue);
    expect((await reader.next())[2]['id'], valid.id);

    final v2 = discovery(monitor, tagsSpec('90'), ts: 10);
    expect((await publish(c, v2))[2], isTrue);
    expect((await reader.next())[2]['id'], v2.id);
    final fromOther = discovery(other, tagsSpec('300'), ts: 11);
    expect((await publish(c, fromOther))[2], isTrue);
    expect((await reader.next())[2]['id'], fromOther.id);

    Event announcement(List<List<String>> tags, {int ts = 0}) =>
        Event.create(monitor,
            kind: 10166, content: '', tags: tags, createdAt: now + ts);
    final announcementValid = announcement([
      ['timeout', 'open', '5000'],
      ['timeout', 'read', '3000'],
      ['frequency', '3600'],
      ['c', 'ws'],
      ['c', 'nip11'],
      ['g', 'ww8p1r4t8'],
    ], ts: 12);
    expect((await publish(c, announcementValid))[2], isTrue);
    expect((await reader.next())[2]['id'], announcementValid.id);
    reader.send(['CLOSE', 'vivo']);

    final byD = await reqUntilEose(c, 'qd', {
      'kinds': [30166],
      '#d': ['wss://some.ejemplo.com/'],
    });
    expect(byD.events.map((e) => e['id']).toSet(), {v2.id, fromOther.id});

    final rejections = <Event>[
      discovery(
          monitor,
          [
            ['n', 'clearnet']
          ],
          ts: 20),
      discovery(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com'],
            ['d', 'wss://b.ejemplo.com'],
          ],
          ts: 21),
      discovery(
          monitor,
          [
            ['d', 'https://ejemplo.com']
          ],
          ts: 22),
      discovery(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com'],
            ['rtt-open', 'rapido'],
          ],
          ts: 23),
      discovery(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com'],
            ['n', 'marte'],
          ],
          ts: 24),
      discovery(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com'],
            ['N', 'sesenta'],
          ],
          ts: 25),
      discovery(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com'],
            ['R', '!gratis'],
          ],
          ts: 26),
      discovery(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com'],
            ['k', '99999'],
          ],
          ts: 27),
      discovery(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com'],
            ['g', 'con espacios'],
          ],
          ts: 28),
      discovery(
          monitor,
          [
            ['d', 'wss://a.ejemplo.com']
          ],
          ts: 29,
          content: 'no json'),
      announcement([
        ['c', 'open']
      ], ts: 30),
      announcement([
        ['frequency', '0']
      ], ts: 31),
      announcement([
        ['frequency', '60'],
        ['timeout', 'open', 'lento'],
      ], ts: 32),
      announcement([
        ['frequency', '60'],
        ['c', 'OPEN'],
      ], ts: 33),
      announcement([
        ['frequency', '60'],
        ['c', 'open'],
        ['c', 'open'],
      ], ts: 34),
    ];
    for (final bad in rejections) {
      final ok = await publish(c, bad);
      expect(ok[2], isFalse, reason: '${bad.kind} ${bad.tags}');
      expect(ok[3], contains('NIP-66'));
    }
    final continues = await reqUntilEose(c, 'q2', {
      'kinds': [30166],
      'authors': [monitor.publicKey],
    });
    expect(continues.events.single['id'], v2.id);

    final info = await rt.info11();
    expect(info['supported_nips'], containsAll([65, 66]));
  });
}
