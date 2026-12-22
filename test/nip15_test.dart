// NIP-15 test over WebSocket: stall 30017 live,
// product 30018 (t categories, #t/#d filter), showcase
// 30019, auction 30020, bid 1021 and confirmation 1022;
// product edit (same d) replaces. Rejections without
// storing: d != id, stall without zones / repeated zone /
// negative cost, product without stall_id / negative price
// / fractional quantity / non-http image / repeated t,
// showcase with non-hex64 merchant, auction without
// starting_bid / duration 0, bid without e / non-integer
// amount, confirmation with a single e / made-up status.
// NIP-11 declares 15 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

void main() {
  test('NIP-15: market stall/product/auction', () async {
    final rt = await start();
    addTearDown(rt.close);
    final merchant = NostrKeys.generate();
    final client = NostrKeys.generate();
    final reader = await rt.connect();
    final cMerchant = await rt.connect();
    final cClient = await rt.connect();
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    reader.send([
      'REQ',
      'vivo',
      {
        'kinds': [30017, 30018, 30019, 30020, 1021, 1022],
      },
    ]);
    expect((await reader.next())[0], 'EOSE');

    Future<Event> liveReceived(Event ev, dynamic conn) async {
      expect((await publish(conn, ev))[2], isTrue);
      final m = await reader.next();
      expect(m[0], 'EVENT');
      expect(m[2]['id'], ev.id);
      return ev;
    }

    final position = await liveReceived(
      Event.create(
        merchant,
        kind: 30017,
        content: jsonEncode({
          'id': 'puesto-mate',
          'name': 'Mates del sur',
          'description': 'Mates y bombillas',
          'currency': 'UYU',
          'shipping': [
            {
              'id': 'uy',
              'name': 'Uruguay',
              'cost': 150,
              'regions': ['Montevideo', 'Canelones'],
            },
            {
              'id': 'retiro',
              'cost': 0,
              'regions': ['Montevideo'],
            },
          ],
        }),
        tags: [
          ['d', 'puesto-mate'],
        ],
        createdAt: now,
      ),
      cMerchant,
    );

    Map<String, dynamic> productJson(num price) => {
      'id': 'mate-1',
      'stall_id': 'puesto-mate',
      'name': 'Mate de calabaza',
      'images': ['https://example.com/mate.jpg'],
      'currency': 'UYU',
      'price': price,
      'quantity': null,
      'specs': [
        ['material', 'calabaza'],
      ],
      'shipping': [
        {'id': 'uy', 'cost': 20},
      ],
    };
    final product = await liveReceived(
      Event.create(
        merchant,
        kind: 30018,
        content: jsonEncode(productJson(900)),
        tags: [
          ['d', 'mate-1'],
          ['t', 'mate'],
          ['t', 'artesania'],
        ],
        createdAt: now + 1,
      ),
      cMerchant,
    );

    final showcase = await liveReceived(
      Event.create(
        merchant,
        kind: 30019,
        content: jsonEncode({
          'name': 'Mercado rioplatense',
          'ui': {'theme': 'claro', 'darkMode': false},
          'merchants': [merchant.publicKey],
        }),
        tags: [
          ['d', 'mercado-1'],
        ],
        createdAt: now + 2,
      ),
      cMerchant,
    );

    final auction = await liveReceived(
      Event.create(
        merchant,
        kind: 30020,
        content: jsonEncode({
          'id': 'mate-unico',
          'stall_id': 'puesto-mate',
          'name': 'Mate único firmado',
          'starting_bid': 10000,
          'start_date': now,
          'duration': 86400,
        }),
        tags: [
          ['d', 'mate-unico'],
        ],
        createdAt: now + 3,
      ),
      cMerchant,
    );

    final offer = await liveReceived(
      Event.create(
        client,
        kind: 1021,
        content: '12000',
        tags: [
          ['e', auction.id],
        ],
        createdAt: now + 4,
      ),
      cClient,
    );

    final confirmation = await liveReceived(
      Event.create(
        merchant,
        kind: 1022,
        content: jsonEncode({'status': 'winner'}),
        tags: [
          ['e', offer.id],
          ['e', auction.id],
        ],
        createdAt: now + 5,
      ),
      cMerchant,
    );
    reader.send(['CLOSE', 'vivo']);

    // Editing the product (same d, newer) replaces.
    final productV2 = Event.create(
      merchant,
      kind: 30018,
      content: jsonEncode(productJson(950)),
      tags: [
        ['d', 'mate-1'],
        ['t', 'mate'],
      ],
      createdAt: now + 6,
    );
    expect((await publish(cMerchant, productV2))[2], isTrue);

    var r = await reqUntilEose(reader, 'por-t', {
      'kinds': [30018],
      '#t': ['mate'],
    });
    expect(r.events.map((e) => e['id']), [productV2.id]);
    r = await reqUntilEose(reader, 'por-d', {
      'kinds': [30017],
      '#d': ['puesto-mate'],
    });
    expect(r.events.map((e) => e['id']), [position.id]);

    final invalid = <(String, Event)>[];
    var t = now + 10;
    void bad(String name, int kind, Object content, List<List<String>> tags) {
      invalid.add((
        name,
        Event.create(
          merchant,
          kind: kind,
          content: content is String ? content : jsonEncode(content),
          tags: tags,
          createdAt: t++,
        ),
      ));
    }

    bad(
      'd different from the id',
      30017,
      {
        'id': 'otro',
        'name': 'X',
        'currency': 'UYU',
        'shipping': [
          {
            'id': 'uy',
            'cost': 1,
            'regions': ['UY'],
          },
        ],
      },
      [
        ['d', 'puesto-x'],
      ],
    );
    bad(
      'stall without zones',
      30017,
      {'id': 'p2', 'name': 'X', 'currency': 'UYU', 'shipping': []},
      [
        ['d', 'p2'],
      ],
    );
    bad(
      'zona repetida',
      30017,
      {
        'id': 'p3',
        'name': 'X',
        'currency': 'UYU',
        'shipping': [
          {
            'id': 'uy',
            'cost': 1,
            'regions': ['UY'],
          },
          {
            'id': 'uy',
            'cost': 2,
            'regions': ['UY'],
          },
        ],
      },
      [
        ['d', 'p3'],
      ],
    );
    bad(
      'costo negativo',
      30017,
      {
        'id': 'p4',
        'name': 'X',
        'currency': 'UYU',
        'shipping': [
          {
            'id': 'uy',
            'cost': -1,
            'regions': ['UY'],
          },
        ],
      },
      [
        ['d', 'p4'],
      ],
    );
    bad(
      'product without stall_id',
      30018,
      {'id': 'x1', 'name': 'X', 'currency': 'UYU', 'price': 1},
      [
        ['d', 'x1'],
      ],
    );
    bad(
      'precio negativo',
      30018,
      {
        'id': 'x2',
        'stall_id': 'puesto-mate',
        'name': 'X',
        'currency': 'UYU',
        'price': -5,
      },
      [
        ['d', 'x2'],
      ],
    );
    bad(
      'quantity fraccionaria',
      30018,
      {
        'id': 'x3',
        'stall_id': 'puesto-mate',
        'name': 'X',
        'currency': 'UYU',
        'price': 1,
        'quantity': 1.5,
      },
      [
        ['d', 'x3'],
      ],
    );
    bad(
      'image not http',
      30018,
      {
        'id': 'x4',
        'stall_id': 'puesto-mate',
        'name': 'X',
        'currency': 'UYU',
        'price': 1,
        'images': ['ftp://example.com/x.jpg'],
      },
      [
        ['d', 'x4'],
      ],
    );
    bad(
      'repeated category',
      30018,
      {
        'id': 'x5',
        'stall_id': 'puesto-mate',
        'name': 'X',
        'currency': 'UYU',
        'price': 1,
      },
      [
        ['d', 'x5'],
        ['t', 'mate'],
        ['t', 'mate'],
      ],
    );
    bad(
      'merchant not hex64',
      30019,
      {
        'merchants': ['no-es-pubkey'],
      },
      [
        ['d', 'mercado-x'],
      ],
    );
    bad(
      'auction without starting_bid',
      30020,
      {'id': 's1', 'stall_id': 'puesto-mate', 'name': 'X'},
      [
        ['d', 's1'],
      ],
    );
    bad(
      'duration cero',
      30020,
      {
        'id': 's2',
        'stall_id': 'puesto-mate',
        'name': 'X',
        'starting_bid': 1,
        'duration': 0,
      },
      [
        ['d', 's2'],
      ],
    );
    bad('offer without e', 1021, '500', []);
    bad('offer non-integer amount', 1021, '12.5', [
      ['e', auction.id],
    ]);
    bad(
      'confirmation single e',
      1022,
      {'status': 'accepted'},
      [
        ['e', offer.id],
      ],
    );
    bad(
      'status inventado',
      1022,
      {'status': 'masomenos'},
      [
        ['e', offer.id],
        ['e', auction.id],
      ],
    );
    bad('content not JSON', 30018, 'no json', [
      ['d', 'x6'],
    ]);

    for (final (name, ev) in invalid) {
      final ok = await publish(cMerchant, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-15'), reason: name);
    }

    r = await reqUntilEose(reader, 'todo', {
      'kinds': [30017, 30018, 30019, 30020, 1021, 1022],
    });
    expect(r.events.map((e) => e['id']).toSet(), {
      position.id,
      productV2.id,
      showcase.id,
      auction.id,
      offer.id,
      confirmation.id,
    }, reason: 'only valid ones, product replaced (not $product)');

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(15));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
