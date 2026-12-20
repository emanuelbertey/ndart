/// NIP-69 test over WebSocket: P2P order kind 38383 (complete
/// spec example live, buy order with fa range and comma
/// pm, replacement by author+kind+d when moving to success,
/// REQ by #f/#k/#s/#y/#z). Rejections without storing or clobbering the
/// valid one: non-empty content, missing/duplicate mandatory,
/// k/s/z outside enum, non-ISO f, non-numeric amt/fa/premium/bond,
/// inverted fa range, empty/repeated pm,
/// expiration before expires_at, malformed source/rating/g.
/// NIP-11 declares 69 (not 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-69: P2P order 38383', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final reader = await rt.connect();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    List<List<String>> base() => [
          ['d', 'orden-1'],
          ['k', 'sell'],
          ['f', 'VES'],
          ['s', 'pending'],
          ['amt', '0'],
          ['fa', '100'],
          ['pm', 'face to face', 'bank transfer'],
          ['premium', '1'],
          [
            'rating',
            '{"total_reviews":1,"total_rating":3.0,'
                '"last_rating":3,"max_rate":5,"min_rate":1}'
          ],
          ['source', 'https://t.me/p2plightning/xxxxxxx'],
          ['network', 'mainnet'],
          ['layer', 'lightning'],
          ['name', 'Nakamoto'],
          ['g', 'u4pruydqqvj'],
          ['bond', '0'],
          ['expires_at', '${now + 3600}'],
          ['expiration', '${now + 7200}'],
          ['y', 'lnp2pbot'],
          ['z', 'order'],
        ];

    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [38383]
      }
    ]);
    expect((await reader.next())[0], 'EOSE');

    // Spec example, live.
    final cAna = await rt.connect();
    final example = Event.create(ana,
        kind: 38383, content: '', tags: base(), createdAt: now);
    final okExample = await publish(cAna, example);
    expect(okExample[2], isTrue, reason: '$okExample');
    var m = await reader.next();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], example.id);
    expect(m[2]['tags'], contains(equals(['z', 'order'])));

    // Buy with fa range, comma-separated pm (spec
    // text) and negative premium, without optionals.
    final purchase = Event.create(ana,
        kind: 38383,
        content: '',
        tags: [
          ['d', 'orden-2'],
          ['k', 'buy'],
          ['f', 'ARS'],
          ['s', 'pending'],
          ['amt', '50000'],
          ['fa', '1000', '5000.50'],
          ['pm', 'transferencia, efectivo'],
          ['premium', '-0.5'],
          ['network', 'signet'],
          ['layer', 'onchain'],
          ['expires_at', '${now + 3600}'],
          ['expiration', '${now + 3600}'],
          ['y', 'mostro'],
          ['z', 'order'],
        ],
        createdAt: now + 1);
    expect((await publish(cAna, purchase))[2], isTrue);
    m = await reader.next();
    expect(m[2]['id'], purchase.id);
    reader.send(['CLOSE', 'vivo']);
    print('live: spec example and buy with fa range');

    // Addressable replacement: same d, success state clobbers
    // the pending one.
    final tagsSuccess = base();
    tagsSuccess[3] = ['s', 'success'];
    final success = Event.create(ana,
        kind: 38383, content: '', tags: tagsSuccess, createdAt: now + 2);
    expect((await publish(cAna, success))[2], isTrue);

    var r = await reqUntilEose(reader, 'q1', {
      'kinds': [38383],
      '#f': ['VES']
    });
    expect(r.events.map((e) => e['id']), [success.id]);
    r = await reqUntilEose(reader, 'q2', {
      'kinds': [38383],
      '#k': ['buy'],
      '#s': ['pending'],
      '#y': ['mostro'],
      '#z': ['order']
    });
    expect(r.events.map((e) => e['id']), [purchase.id]);
    print('REQ #f only success (replaced); #k/#s/#y/#z the buy');

    // Invalid shape: does not get in, is not stored, does not clobber.
    List<List<String>> withTag(String name, List<String>? tag) => [
          for (final t in base())
            if (t[0] != name) t,
          if (tag != null) tag,
        ];
    final invalid = <(String, List<List<String>>, String)>[
      ('without d', withTag('d', null), ''),
      (
        'd duplicado',
        [
          ...base(),
          ['d', 'otra']
        ],
        ''
      ),
      ('without expiration', withTag('expiration', null), ''),
      ('k outside enum', withTag('k', ['k', 'hold']), ''),
      ('f lowercase', withTag('f', ['f', 'ves']), ''),
      ('s outside enum', withTag('s', ['s', 'open']), ''),
      ('amt decimal', withTag('amt', ['amt', '1.5']), ''),
      ('amt negativo', withTag('amt', ['amt', '-1']), ''),
      ('fa cero', withTag('fa', ['fa', '0']), ''),
      ('fa rango invertido', withTag('fa', ['fa', '500', '100']), ''),
      ('fa tres montos', withTag('fa', ['fa', '1', '2', '3']), ''),
      ('pm empty', withTag('pm', ['pm', '']), ''),
      ('pm empty comma', withTag('pm', ['pm', 'cash,,bank']), ''),
      ('pm repetido', withTag('pm', ['pm', 'Cash', 'cash']), ''),
      ('premium texto', withTag('premium', ['premium', 'alto']), ''),
      ('uppercase network', withTag('network', ['network', 'Mainnet']), ''),
      ('z not order', withTag('z', ['z', 'trade']), ''),
      (
        'expiration antes que expires_at',
        withTag('expiration', ['expiration', '${now + 60}']),
        ''
      ),
      ('source not a URL', withTag('source', ['source', 't.me/x']), ''),
      ('rating not JSON', withTag('rating', ['rating', 'bueno']), ''),
      ('rating negativo', withTag('rating', ['rating', '{"a":-1}']), ''),
      ('g not geohash', withTag('g', ['g', 'a!']), ''),
      ('bond decimal', withTag('bond', ['bond', '0.5']), ''),
      ('content not empty', base(), 'vendo sats'),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, tags, content) = invalid[i];
      final ev = Event.create(ana,
          kind: 38383, content: content, tags: tags, createdAt: now + 10 + i);
      final ok = await publish(cAna, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-69'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(reader, 'q3', {
      'kinds': [38383]
    });
    expect(r.events.map((e) => e['id']).toSet(), {success.id, purchase.id});
    print('only the 2 valid ones stored, success unclobbered');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(69));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
