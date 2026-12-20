/// NIP-CC test over WebSocket: the owner publishes the treasure
/// 37516 from the spec example (geohashes `g` in 3-to-8
/// prefixes, `D`/`T`/`S`, type, hint, image and preferred
/// relay `r` ws(s)), edits it and replaces by `d`; a
/// seeker leaves a verified found log 7516 with the
/// embedded 7517 signed by the verification key
/// (finder = author, `naddr` = the treasure), the loose 7517
/// proof also gets in, another leaves a `dnf` 1111 NIP-22 log
/// over the treasure and the owner removes it with `archived`;
/// the 37517 collection groups two treasures and is served by
/// `#a`/`#g`. Rejections without storing or clobbering the valid
/// card: without `d`/`name`/`g`/`D`/`T`/`S`, `D` outside
/// 1-5, unknown `S`, broken/repeated/non-prefix geohash,
/// two `mission`, non-ws(s) `r`, non-hex `verification`,
/// `first-to-find` without verification, `F` without
/// first-to-find, 7516 without `a`/to another kind/with proof from
/// another finder/another treasure/touched signature, 7517 with content
/// that does not name the finder or `a` without naddr, 1111 with unknown log
/// `t` or foreign `archived` and 37517 without `a`/
/// with repeated treasure/unknown `theme`. NIP-11 declares
/// CC in extensions (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip19.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test(
      'NIP-CC: treasure 37516, logs 7516/1111, proof 7517, '
      'collection 37517', () async {
    final rt = await start();
    addTearDown(rt.close);
    final owner = NostrKeys.generate();
    final searcher = NostrKeys.generate();
    final other = NostrKeys.generate();
    final keyVerification = NostrKeys.generate();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cOwner = await rt.connect();
    final cSearcher = await rt.connect();
    final cOther = await rt.connect();
    final cReader = await rt.connect();

    cReader.send([
      'REQ',
      'vivo',
      {
        'kinds': [37516, 7516]
      }
    ]);
    expect((await cReader.next())[0], 'EOSE');

    List<List<String>> tagsTreasure(String name) => [
          ['d', 'first-treasure-1748619568668'],
          ['name', name],
          ['g', 'u4x'],
          ['g', 'u4xs'],
          ['g', 'u4xsu'],
          ['g', 'u4xsu6'],
          ['g', 'u4xsu6r'],
          ['g', 'u4xsu6ry'],
          ['g', 'u4xsu6ryb'],
          ['D', '1'],
          ['T', '1'],
          ['S', 'small'],
          ['t', 'traditional'],
          ['hint', 'In the branches'],
          ['image', 'https://blossom.primal.net/ejemplo.jpg'],
          ['r', 'wss://relay.example'],
          ['verification', keyVerification.publicKey],
        ];
    final treasure = Event.create(owner,
        kind: 37516,
        content: 'The first Nostr treasure!',
        tags: tagsTreasure('First Treasure'),
        createdAt: now);
    expect((await publish(cOwner, treasure))[2], isTrue);
    var m = await cReader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], treasure.id);

    // Edit: same author+kind+d replaces; the old one does not clobber.
    final treasure2 = Event.create(owner,
        kind: 37516,
        content: 'The first Nostr treasure!',
        tags: tagsTreasure('First Treasure (v2)'),
        createdAt: now + 10);
    expect((await publish(cOwner, treasure2))[2], isTrue);
    expect((await cReader.next())[2]['id'], treasure2.id);
    final treasureOld = Event.create(owner,
        kind: 37516,
        content: 'viejo',
        tags: tagsTreasure('Viejo'),
        createdAt: now + 5);
    expect((await publish(cOwner, treasureOld))[2], isTrue);

    // Second first-to-find + art treasure with mission, for
    // the collection and so valid F/modifiers get in.
    final treasureFtf = Event.create(owner,
        kind: 37516,
        content: 'Linocut, edition of 1.',
        tags: [
          ['d', 'linocut-1'],
          ['name', 'Linocut Aftermath'],
          ['g', 'u4xsu6ry'],
          ['D', '2'],
          ['T', '2'],
          ['S', 'small'],
          ['t', 'traditional'],
          ['n', 'first-to-find'],
          ['n', 'art'],
          ['n', 'modificador-futuro'],
          ['mission', 'Bring a token of nature'],
          ['verification', keyVerification.publicKey],
        ],
        createdAt: now + 11);
    expect((await publish(cOwner, treasureFtf))[2], isTrue);
    expect((await cReader.next())[2]['id'], treasureFtf.id);

    // Proof 7517: the hidden key at the place signs it,
    // names the seeker and points to the treasure by naddr.
    final coord = '37516:${owner.publicKey}:first-treasure-1748619568668';
    final naddr =
        encodeNaddr('first-treasure-1748619568668', owner.publicKey, 37516);
    Event proof(NostrKeys finder, String destination, int t) => Event.create(
        keyVerification,
        kind: 7517,
        content: 'Geocache verification for ${encodeNpub(finder.publicKey)}',
        tags: [
          ['a', '${finder.publicKey}:$destination']
        ],
        createdAt: t);
    final proofSearcher = proof(searcher, naddr, now + 12);
    // Loose it also gets in (spec redundancy).
    expect((await publish(cSearcher, proofSearcher))[2], isTrue);

    // Verified found log: coherent embedded proof.
    final log = Event.create(searcher,
        kind: 7516,
        content: 'Found it! Great hiding spot.',
        tags: [
          ['a', coord],
          ['image', 'https://example.com/foto.jpg'],
          ['verification', jsonEncode(proofSearcher.toJson())],
        ],
        createdAt: now + 13);
    expect((await publish(cSearcher, log))[2], isTrue);
    m = await cReader.next();
    expect(m[2]['id'], log.id);
    cReader.send(['CLOSE', 'vivo']);

    // dnf log 1111 NIP-22 over the treasure and owner removal.
    List<List<String>> tagsLog(String type) => [
          ['A', coord],
          ['K', '37516'],
          ['P', owner.publicKey],
          ['a', coord],
          ['k', '37516'],
          ['p', owner.publicKey],
          ['t', type],
        ];
    final dnf = Event.create(other,
        kind: 1111,
        content: 'Searched for 30 minutes but couldnt find it.',
        tags: tagsLog('dnf'),
        createdAt: now + 14);
    expect((await publish(cOther, dnf))[2], isTrue);
    final withdrawal = Event.create(owner,
        kind: 1111,
        content: 'Retirado, gracias por buscar.',
        tags: tagsLog('archived'),
        createdAt: now + 15);
    expect((await publish(cOwner, withdrawal))[2], isTrue);

    // Collection 37517 with the two treasures, order preserved.
    final coordFtf = '37516:${owner.publicKey}:linocut-1';
    final collection = Event.create(other,
        kind: 37517,
        content: 'Explore the festival grounds!',
        tags: [
          ['d', 'ren-fest-hunt'],
          ['title', 'Texas Ren Fest Treasure Hunt'],
          ['description', 'Find all the hidden treasures!'],
          ['image', 'https://blossom.primal.net/banner.jpg'],
          ['g', 'u4x'],
          ['g', 'u4xs'],
          ['theme', 'adventure'],
          ['map', 'adventure'],
          ['a', coord],
          ['a', coordFtf, 'wss://relay.example'],
        ],
        createdAt: now + 16);
    expect((await publish(cOther, collection))[2], isTrue);

    var request = await reqUntilEose(cReader, 'tesoros', {
      'kinds': [37516],
      '#g': ['u4xsu6ry']
    });
    expect(
        request.events.map((e) => e['id']).toSet(), {treasure2.id, treasureFtf.id});
    request = await reqUntilEose(cReader, 'logs', {
      'kinds': [7516],
      '#a': [coord]
    });
    expect(request.events.map((e) => e['id']), [log.id]);
    request = await reqUntilEose(cReader, 'hilo', {
      'kinds': [1111],
      '#A': [coord]
    });
    expect(request.events.map((e) => e['id']).toSet(), {dnf.id, withdrawal.id});
    request = await reqUntilEose(cReader, 'coleccion', {
      'kinds': [37517],
      '#a': [coordFtf]
    });
    expect(request.events.map((e) => e['id']), [collection.id]);
    print('CC: treasure replaces, verified log, dnf/removal '
        'and collection OK');

    // Rejections: neither stored nor clobbering the valid card.
    List<List<String>> withoutTag(String name) =>
        tagsTreasure('X').where((t) => t[0] != name).toList();
    List<List<String>> withTag(String name, List<String> tag) =>
        [for (final t in tagsTreasure('X')) t[0] == name ? tag : t];
    final proofOther = proof(other, naddr, now + 17);
    final naddrOther = encodeNaddr('linocut-1', owner.publicKey, 37516);
    final proofOtherTreasure = proof(searcher, naddrOther, now + 18);
    final proofTampered = proofSearcher.toJson()
      ..['content'] = 'Geocache verification for otro';
    final invalid = <(String, NostrKeys, int, String, List<List<String>>)>[
      ('37516 without d', owner, 37516, '', withoutTag('d')),
      ('37516 without name', owner, 37516, '', withoutTag('name')),
      ('37516 without g', owner, 37516, '', withoutTag('g')),
      ('37516 without D', owner, 37516, '', withoutTag('D')),
      ('37516 without T', owner, 37516, '', withoutTag('T')),
      ('37516 without S', owner, 37516, '', withoutTag('S')),
      ('37516 D out of range', owner, 37516, '', withTag('D', ['D', '6'])),
      ('37516 S desconocido', owner, 37516, '', withTag('S', ['S', 'enorme'])),
      (
        '37516 geohash roto',
        owner,
        37516,
        '',
        [
          ...withoutTag('g'),
          ['g', 'ailo']
        ]
      ),
      (
        '37516 geohash repetido',
        owner,
        37516,
        '',
        [
          ...tagsTreasure('X'),
          ['g', 'u4x']
        ]
      ),
      (
        '37516 geohash no prefijo',
        owner,
        37516,
        '',
        [
          ...withoutTag('g'),
          ['g', 'u4x'],
          ['g', 'ezjmg']
        ]
      ),
      (
        '37516 dos mission',
        owner,
        37516,
        '',
        [
          ...tagsTreasure('X'),
          ['mission', 'una'],
          ['mission', 'otra'],
        ]
      ),
      (
        '37516 r no ws',
        owner,
        37516,
        '',
        withTag('r', ['r', 'https://relay.example'])
      ),
      (
        '37516 verification no hex',
        owner,
        37516,
        '',
        withTag('verification', ['verification', 'no-hex'])
      ),
      (
        '37516 first-to-find sin verification',
        owner,
        37516,
        '',
        [
          ...withoutTag('verification'),
          ['n', 'first-to-find']
        ]
      ),
      (
        '37516 F sin first-to-find',
        owner,
        37516,
        '',
        [
          ...tagsTreasure('X'),
          ['F', searcher.publicKey]
        ]
      ),
      ('7516 without a', searcher, 7516, 'Found!', []),
      (
        '7516 a otro kind',
        searcher,
        7516,
        'Found!',
        [
          ['a', '30023:${owner.publicKey}:articulo']
        ]
      ),
      (
        '7516 prueba de otro finder',
        searcher,
        7516,
        'Found!',
        [
          ['a', coord],
          ['verification', jsonEncode(proofOther.toJson())],
        ]
      ),
      (
        '7516 prueba de otro tesoro',
        searcher,
        7516,
        'Found!',
        [
          ['a', coord],
          ['verification', jsonEncode(proofOtherTreasure.toJson())],
        ]
      ),
      (
        '7516 prueba firma tocada',
        searcher,
        7516,
        'Found!',
        [
          ['a', coord],
          ['verification', jsonEncode(proofTampered)],
        ]
      ),
      (
        '7517 content no nombra finder',
        keyVerification,
        7517,
        'Geocache verification for ${encodeNpub(other.publicKey)}',
        [
          ['a', '${searcher.publicKey}:$naddr']
        ]
      ),
      (
        '7517 a sin naddr',
        keyVerification,
        7517,
        'Geocache verification for ${encodeNpub(searcher.publicKey)}',
        [
          ['a', '${searcher.publicKey}:$coord']
        ]
      ),
      ('1111 unknown log t', other, 1111, 'nota', tagsLog('magia')),
      ('1111 archived ajeno', other, 1111, 'retiro', tagsLog('archived')),
      (
        '37517 sin a',
        other,
        37517,
        '',
        [
          ['d', 'coleccion-x'],
          ['title', 'X'],
        ]
      ),
      (
        '37517 tesoro repetido',
        other,
        37517,
        '',
        [
          ['d', 'coleccion-x'],
          ['title', 'X'],
          ['a', coord],
          ['a', coord],
        ]
      ),
      (
        '37517 theme desconocido',
        other,
        37517,
        '',
        [
          ['d', 'coleccion-x'],
          ['title', 'X'],
          ['theme', 'neon'],
          ['a', coord],
        ]
      ),
    ];
    for (final (i, (name, keys, kind, content, tags))
        in invalid.indexed) {
      final ev = Event.create(keys,
          kind: kind, content: content, tags: tags, createdAt: now + 100 + i);
      final ok = await publish(cReader, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-CC'), reason: name);
    }
    print('CC: ${invalid.length} rejections without storing');

    request = await reqUntilEose(cReader, 'final', {
      'kinds': [37516, 7516, 37517]
    });
    expect(request.events.map((e) => e['id']).toSet(),
        {treasure2.id, treasureFtf.id, log.id, collection.id});

    final info = await rt.info11();
    expect(info['supported_nip_extensions'], contains('CC'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
    print('CC: NIP-11 declares CC in extensions, without 65/66');
  });
}
