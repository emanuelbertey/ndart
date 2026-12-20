/// NIP-12 test over WebSocket: generic tag queries
/// `#<one letter>` (lowercase or uppercase) over stored stuff in
/// SQLite and in live broadcast. OR between values of the same
/// letter, AND between distinct letters, exact value (not prefix,
/// case-sensitive), empty list matches nothing, a multi-letter
/// tag is not indexed as `#t` and a `#xx` or `#1` filter
/// is rejected with CLOSED `unsupported:` instead of
/// being ignored (would match everything). COUNT uses the same semantics.
/// NIP-11 declares 12 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-12: #<letter> filter stored, live and COUNT', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();

    // Ana: several letters, uppercase included, multi-letter
    // tag and valueless tag (must not match any #x).
    final fromAna = Event.create(ana,
        kind: 1,
        content: 'nota con tags genéricos',
        tags: [
          ['x', 'abc123', 'extra'],
          ['g', 'u4pruy'],
          ['Z', 'Mayuscula'],
          ['t', 'nostr'],
          ['tema', 'nostr'],
          ['y'],
        ],
        createdAt: now);
    expect((await publish(cAna, fromAna))[2], isTrue);
    // Beto: shares #x, differs in #g, without #Z.
    final fromBeto = Event.create(beto,
        kind: 1,
        content: 'otra nota',
        tags: [
          ['x', 'abc123'],
          ['g', 'ezjmg'],
          ['t', 'mate'],
        ],
        createdAt: now + 10);
    expect((await publish(cBeto, fromBeto))[2], isTrue);

    Future<Set<String>> ids(Map<String, dynamic> filter) async {
      final r = await reqUntilEose(cReader, 'q-${filter.hashCode}', filter);
      expect(r.eose[0], 'EOSE', reason: '$filter -> ${r.eose}');
      return {for (final e in r.events) e['id'] as String};
    }

    // Any letter, not only e/p/t: #x and #g.
    expect(
        await ids({
          '#x': ['abc123']
        }),
        {fromAna.id, fromBeto.id});
    expect(
        await ids({
          '#g': ['u4pruy']
        }),
        {fromAna.id});
    // Uppercase is another letter and the value is case-sensitive.
    expect(
        await ids({
          '#Z': ['Mayuscula']
        }),
        {fromAna.id});
    expect(
        await ids({
          '#Z': ['mayuscula']
        }),
        isEmpty);
    expect(
        await ids({
          '#z': ['Mayuscula']
        }),
        isEmpty);
    // OR between values of the same letter.
    expect(
        await ids({
          '#t': ['nostr', 'mate']
        }),
        {fromAna.id, fromBeto.id});
    // AND between distinct letters.
    expect(
        await ids({
          '#x': ['abc123'],
          '#g': ['ezjmg']
        }),
        {fromBeto.id});
    expect(
        await ids({
          '#x': ['abc123'],
          '#g': ['no-esta']
        }),
        isEmpty);
    // Exact value: prefix is not enough; empty list, nothing.
    expect(
        await ids({
          '#x': ['abc']
        }),
        isEmpty);
    expect(await ids({'#x': <String>[]}), isEmpty);
    // The valueless ['y'] tag and ['tema', ...] are not indexed.
    expect(
        await ids({
          '#y': ['nostr']
        }),
        isEmpty);
    print('#x/#g/#Z/#t filters OR+AND exact: OK');

    // COUNT (NIP-45) with the same generic tag semantics.
    cReader.send([
      'COUNT',
      'conteo',
      {
        '#x': ['abc123'],
        '#t': ['nostr', 'mate']
      }
    ]);
    final count = await cReader.next();
    expect(count[0], 'COUNT');
    expect((count[2] as Map)['count'], 2);

    // Filter that is not #<one letter>: CLOSED unsupported, not
    // silently ignored returning everything.
    for (final key in ['#tema', '#1', '#']) {
      final r = await reqUntilEose(cReader, 'malo-$key', {
        key: ['nostr']
      });
      expect(r.eose[0], 'CLOSED', reason: '$key -> ${r.eose}');
      expect(r.eose[2], contains('unsupported'));
      expect(r.events, isEmpty);
    }
    print('#tema/#1/# rejection with CLOSED unsupported: OK');

    // Live: only what meets every letter arrives.
    cReader.send([
      'REQ',
      'vivo',
      {
        '#x': ['abc123'],
        '#g': ['u4pruy']
      }
    ]);
    // First the stored stuff that meets (fromAna), then EOSE.
    var m = await cReader.next();
    expect(m[0], 'EVENT');
    expect((m[2] as Map)['id'], fromAna.id);
    expect((await cReader.next())[0], 'EOSE');

    final doesNotMeet = Event.create(beto,
        kind: 1,
        content: 'x sí, g no',
        tags: [
          ['x', 'abc123'],
          ['g', 'ezjmg'],
        ],
        createdAt: now + 20);
    expect((await publish(cBeto, doesNotMeet))[2], isTrue);
    final meets = Event.create(ana,
        kind: 1,
        content: 'x y g sí',
        tags: [
          ['x', 'abc123'],
          ['g', 'u4pruy'],
        ],
        createdAt: now + 30);
    expect((await publish(cAna, meets))[2], isTrue);
    m = await cReader.next();
    expect(m[0], 'EVENT');
    expect((m[2] as Map)['id'], meets.id,
        reason: 'the one not meeting #g should not have been broadcast');
    cReader.send(['CLOSE', 'vivo']);
    print('live broadcast #x+#g: OK');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(12));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
