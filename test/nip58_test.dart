// NIP-58 badges test over WebSocket: Ana 30009 definition
// (d/name/description/image/thumb, spec bravery example),
// edit replacing by author+d, kind 8 award to
// Beto and Carla live by `#p`, Beto 10008 profile with a/e
// pair + set reference, Beto 30008 set; `#a`/`#p`/
// `#d` filters; rejections without storing (30009 without d / duplicate d /
// non-URL image / broken dimensions / duplicate name, award
// without a / a from another issuer / a non-30009 / without p / broken p /
// repeated p, profile with a without e / orphan e / a non-30009 /
// repeated pair, set with a 30008); NIP-11 declares 58 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-58: badge definition, award, profile and set', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate(); // issuer
    final beto = NostrKeys.generate(); // awarded, exhibits
    final carla = NostrKeys.generate(); // awarded
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();

    // The reader listens to awards for Beto live by #p.
    cReader.send([
      'REQ',
      'premios',
      {
        'kinds': [8],
        '#p': [beto.publicKey],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // 1) Bravery definition (spec example).
    final definition = Event.create(
      ana,
      kind: 30009,
      content: '',
      tags: [
        ['d', 'bravery'],
        ['name', 'Medal of Bravery'],
        ['description', 'Awarded to users demonstrating bravery'],
        ['image', 'https://example.com/bravery.png', '1024x1024'],
        ['thumb', 'https://example.com/bravery_256.png', '256x256'],
      ],
      createdAt: now,
    );
    expect((await publish(cAna, definition))[2], isTrue);
    final coord = '30009:${ana.publicKey}:bravery';

    // 2) Award to Beto and Carla: arrives live to the reader.
    final prize = Event.create(
      ana,
      kind: 8,
      content: '',
      tags: [
        ['a', coord],
        ['p', beto.publicKey, 'ws://127.0.0.1'],
        ['p', carla.publicKey],
      ],
      createdAt: now + 1,
    );
    expect((await publish(cAna, prize))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[1], 'premios');
    expect(live[2]['id'], prize.id);
    print('live kind 8 award: ${live[2]['tags']}');
    cReader.send(['CLOSE', 'premios']);

    // 3) Beto 30008 set with the a/e pair, and 10008 profile that
    // exhibits the pair and also references the whole set.
    final set = Event.create(
      beto,
      kind: 30008,
      content: '',
      tags: [
        ['d', 'logros'],
        ['title', 'Mis logros'],
        ['a', coord],
        ['e', prize.id, 'ws://127.0.0.1'],
      ],
      createdAt: now + 2,
    );
    expect((await publish(cBeto, set))[2], isTrue);
    final coordSet = '30008:${beto.publicKey}:logros';
    final profile = Event.create(
      beto,
      kind: 10008,
      content: '',
      tags: [
        ['a', coord],
        ['e', prize.id, 'ws://127.0.0.1'],
        ['a', coordSet],
      ],
      createdAt: now + 3,
    );
    expect((await publish(cBeto, profile))[2], isTrue);

    // 4) Definition edit: replaces by author+d.
    final edit = Event.create(
      ana,
      kind: 30009,
      content: '',
      tags: [
        ['d', 'bravery'],
        ['name', 'Medalla de Valentía'],
      ],
      createdAt: now + 4,
    );
    expect((await publish(cAna, edit))[2], isTrue);

    // Stored filters.
    Future<List<String>> ids(Map<String, dynamic> filter, String id) async {
      final r = await reqUntilEose(cReader, id, filter);
      return [for (final e in r.events) e['id'] as String];
    }

    expect(
      await ids({
        'kinds': [30009],
        'authors': [ana.publicKey],
      }, 'q-def'),
      [edit.id],
      reason: 'the edit replaced the original definition',
    );
    expect(
      await ids({
        'kinds': [8],
        '#a': [coord],
      }, 'q-premio-a'),
      [prize.id],
    );
    expect(
      await ids({
        'kinds': [8],
        '#p': [carla.publicKey],
      }, 'q-premio-p'),
      [prize.id],
    );
    expect(
      await ids({
        'kinds': [30008],
        '#d': ['logros'],
      }, 'q-set'),
      [set.id],
    );
    expect(
      await ids({
        'kinds': [10008],
        'authors': [beto.publicKey],
      }, 'q-perfil'),
      [profile.id],
    );
    print('#a/#p/#d filters + 30009 replacement: OK');

    // Rejections: OK false with NIP-58 and not stored.
    final coordForeign = '30009:${carla.publicKey}:bravery';
    final invalid = <(String, NostrKeys, int, List<List<String>>)>[
      (
        '30009 sin d',
        ana,
        30009,
        [
          ['name', 'Sin d'],
        ],
      ),
      (
        '30009 d duplicado',
        ana,
        30009,
        [
          ['d', 'x'],
          ['d', 'y'],
        ],
      ),
      (
        '30009 image no URL',
        ana,
        30009,
        [
          ['d', 'x'],
          ['image', 'bravery.png'],
        ],
      ),
      (
        '30009 dimensiones rotas',
        ana,
        30009,
        [
          ['d', 'x'],
          ['thumb', 'https://example.com/t.png', 'grande'],
        ],
      ),
      (
        '30009 name duplicado',
        ana,
        30009,
        [
          ['d', 'x'],
          ['name', 'Uno'],
          ['name', 'Dos'],
        ],
      ),
      (
        'premio sin a',
        ana,
        8,
        [
          ['p', beto.publicKey],
        ],
      ),
      (
        'premio de otro emisor',
        ana,
        8,
        [
          ['a', coordForeign],
          ['p', beto.publicKey],
        ],
      ),
      (
        'premio a no 30009',
        ana,
        8,
        [
          ['a', '30023:${ana.publicKey}:articulo'],
          ['p', beto.publicKey],
        ],
      ),
      (
        'premio sin p',
        ana,
        8,
        [
          ['a', coord],
        ],
      ),
      (
        'premio p roto',
        ana,
        8,
        [
          ['a', coord],
          ['p', 'xyz'],
        ],
      ),
      (
        'premio p repetido',
        ana,
        8,
        [
          ['a', coord],
          ['p', beto.publicKey],
          ['p', beto.publicKey],
        ],
      ),
      (
        'perfil a sin e',
        beto,
        10008,
        [
          ['a', coord],
        ],
      ),
      (
        'perfil e huérfano',
        beto,
        10008,
        [
          ['e', prize.id],
        ],
      ),
      (
        'perfil a no 30009',
        beto,
        10008,
        [
          ['a', '30023:${ana.publicKey}:articulo'],
          ['e', prize.id],
        ],
      ),
      (
        'perfil par repetido',
        beto,
        10008,
        [
          ['a', coord],
          ['e', prize.id],
          ['a', coord],
          ['e', prize.id],
        ],
      ),
      (
        'set con a 30008',
        beto,
        30008,
        [
          ['d', 'otro'],
          ['a', coordSet],
          ['e', prize.id],
        ],
      ),
    ];
    var t = now + 10;
    for (final (name, keys, kind, tags) in invalid) {
      final ev = Event.create(
        keys,
        kind: kind,
        content: '',
        tags: tags,
        createdAt: t++,
      );
      final ok = await publish(keys == ana ? cAna : cBeto, ev);
      print('rejection $name: $ok');
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-58'), reason: name);
    }
    // Nothing invalid clobbered the valid: the edit, an award,
    // a profile and a set remain.
    expect(
      await ids({
        'kinds': [30009],
        'authors': [ana.publicKey],
      }, 'q-def2'),
      [edit.id],
    );
    expect(
      await ids({
        'kinds': [8],
        'authors': [ana.publicKey],
      }, 'q-premios2'),
      [prize.id],
    );
    expect(
      await ids({
        'kinds': [10008],
        'authors': [beto.publicKey],
      }, 'q-perfil2'),
      [profile.id],
    );
    expect(
      await ids({
        'kinds': [30008],
        'authors': [beto.publicKey],
      }, 'q-set2'),
      [set.id],
    );

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(58));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
