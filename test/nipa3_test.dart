/// NIP-A3 test over WebSocket: `payto` payment destinations
/// kind 10133. Spec example live (bitcoin, nano
/// and unknown type), common types (`lightning`,
/// `cashme`, `bip352`), same type with two addresses and
/// address with its own scheme (`bitcoincash:`); the
/// new version replaces the previous one (replaceable
/// by author) and a 10133 without `payto` empties the list. The
/// tag is also validated in another kind (a note with
/// well-formed `payto` gets in). Rejections without storing or
/// clobbering the valid list: uppercase type / with space
/// / starting with digit / empty, empty address or
/// with spaces, tag with too few or too many elements and
/// repeated exact pair. NIP-11 declares A3 in extensions
/// (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-A3: payto payment destinations kind 10133', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final reader = await rt.connect();
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [10133, 1]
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

    // Spec example, as is.
    final spec = await liveReceived(
        Event.create(ana,
            kind: 10133,
            content: '',
            tags: [
              [
                'payto',
                'bitcoin',
                'bc1qxq66e0t8d7ugdecwnmv58e90tpry23nc84pg9k'
              ],
              [
                'payto',
                'nano',
                'nano_1dctqbmqxfppo9pswbm6kg9d4s4mbraqn8i4m7ob9gnzz91aurmuho48jx3c'
              ],
              ['payto', 'unknowntype', 'l7tbta5b9xze6ckkfc99uohzxd009b0r'],
            ],
            createdAt: now),
        cAna);

    // Common types, same type twice with distinct
    // addresses and address with its scheme (bitcoincash:).
    final v2 = await liveReceived(
        Event.create(ana,
            kind: 10133,
            content: '',
            tags: [
              ['payto', 'lightning', 'ana@ejemplo.com'],
              ['payto', 'cashme', r'$ana'],
              ['payto', 'bip352', 'sp1qejemplo'],
              ['payto', 'bitcoin', 'bc1qprimera'],
              ['payto', 'bitcoin', 'bc1qsegunda'],
              ['payto', 'bitcoincash', 'bitcoincash:qejemplo'],
            ],
            createdAt: now + 1),
        cAna);

    // Another author coexists: replacement is by author.
    final fromBeto = await liveReceived(
        Event.create(beto,
            kind: 10133,
            content: '',
            tags: [
              ['payto', 'paypal', 'beto.ejemplo'],
            ],
            createdAt: now + 2),
        cBeto);

    // The tag is validated wherever it appears: note with ok payto.
    final note = await liveReceived(
        Event.create(ana,
            kind: 1,
            content: 'Si quieren colaborar, acá va mi destino.',
            tags: [
              ['payto', 'lightning', 'ana@ejemplo.com'],
            ],
            createdAt: now + 3),
        cAna);
    reader.send(['CLOSE', 'vivo']);

    // Only Ana last version, not the spec one.
    var r = await reqUntilEose(reader, 'ana', {
      'kinds': [10133],
      'authors': [ana.publicKey]
    });
    expect(r.events.map((e) => e['id']), [v2.id]);
    expect(r.events.single['tags'], hasLength(6));
    r = await reqUntilEose(reader, 'todos', {
      'kinds': [10133]
    });
    expect(r.events.map((e) => e['id']).toSet(), {v2.id, fromBeto.id});
    expect(spec.id, isNot(v2.id));

    final invalid = <(String, Event)>[];
    var t = now + 10;
    void bad(String name, List<List<String>> tags, {int kind = 10133}) {
      invalid.add((
        name,
        Event.create(ana, kind: kind, content: '', tags: tags, createdAt: t++)
      ));
    }

    bad('uppercase type', [
      ['payto', 'Bitcoin', 'bc1qejemplo']
    ]);
    bad('type with space', [
      ['payto', 'bit coin', 'bc1qejemplo']
    ]);
    bad('type starts with digit', [
      ['payto', '352bip', 'sp1qejemplo']
    ]);
    bad('empty type', [
      ['payto', '', 'bc1qejemplo']
    ]);
    bad('empty address', [
      ['payto', 'bitcoin', '']
    ]);
    bad('address with spaces', [
      ['payto', 'paypal', 'ana ejemplo']
    ]);
    bad('tag incompleto', [
      ['payto', 'bitcoin']
    ]);
    bad('tag with extra elements', [
      ['payto', 'bitcoin', 'bc1qejemplo', 'extra']
    ]);
    bad('par exacto repetido', [
      ['payto', 'bitcoin', 'bc1qejemplo'],
      ['payto', 'bitcoin', 'bc1qejemplo'],
    ]);
    bad(
        'payto mal formado en nota',
        [
          ['payto', 'LIGHTNING', 'ana@ejemplo.com']
        ],
        kind: 1);

    for (final (name, ev) in invalid) {
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-A3'), reason: name);
      print('  rejection $name: ${ok[3]}');
    }

    // The rejections did not clobber Ana valid list.
    r = await reqUntilEose(reader, 'ana-sigue', {
      'kinds': [10133],
      'authors': [ana.publicKey]
    });
    expect(r.events.map((e) => e['id']), [v2.id]);

    // Emptying: 10133 without payto replaces and removes destinations.
    final empty = Event.create(ana,
        kind: 10133, content: '', tags: [], createdAt: now + 30);
    expect((await publish(cAna, empty))[2], isTrue);
    r = await reqUntilEose(reader, 'ana-vacia', {
      'kinds': [10133],
      'authors': [ana.publicKey]
    });
    expect(r.events.map((e) => e['id']), [empty.id]);
    expect(r.events.single['tags'], isEmpty);

    // The note with payto was stored.
    r = await reqUntilEose(reader, 'nota', {
      'kinds': [1],
      'authors': [ana.publicKey]
    });
    expect(r.events.map((e) => e['id']), [note.id]);

    final info = await rt.info11();
    print('supported_nip_extensions: '
        '${info['supported_nip_extensions']}');
    expect(info['supported_nip_extensions'], contains('A3'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
