// NIP-57 zaps test over WebSocket: Beto note carries zap split
// `zap` tags (Ana weight 2, Carla weight 1), Ana builds the zap
// request kind 9734 (publishing it in the relay is rejected: it goes to the
// LNURL callback) and the LNURL server publishes the receipt
// kind 9735 with a real-shaped BOLT11 invoice (bech32, `h` field
// = SHA-256 of the description, `p` = SHA-256 of the preimage,
// HRP amount = amount tag), arriving live and queried
// by `#p`/`#e`; a second receipt zaps an article by
// `a` tag, without P or preimage. Rejections without storing: non-empty
// content, absent/duplicate bolt11/broken checksum/with `d` field
// instead of `h`, description that does not hash, preimage that
// does not match, description non-JSON / non-9734 / broken signature,
// request without relays or with http relays, amount different from
// the invoice / zero / non-integer, broken lnurl, receipt p/P/e/a
// not matching the request, broken/duplicate p,
// short preimage and broken zap split tag (zero weight, http
// relay, repeated or broken pubkey). NIP-11 declares 57 (not 65/66).
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:ndart/bech32.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/hex.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

const _charset = 'qpzry9x8gf2tvdw0s3jn54khce6mua7l';

List<int> _a5bits(List<int> bytes) {
  var acc = 0, bits = 0;
  final out = <int>[];
  for (final b in bytes) {
    acc = (acc << 8) | b;
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      out.add((acc >> bits) & 31);
    }
  }
  if (bits > 0) out.add((acc << (5 - bits)) & 31);
  return out;
}

/// Zap BOLT11 invoice: HRP with amount, timestamp, `p`
/// (payment_hash) and `h` (description_hash) fields —or text `d`
/// if [withDescriptionText]— and filler signature (the
/// relay validates shape and hashes, not the Lightning signature).
String _bolt11(
  String hrp,
  String description,
  List<int> preimage, {
  bool withDescriptionText = false,
}) {
  final payment = sha256.convert(preimage).bytes;
  final hashDesc = sha256.convert(utf8.encode(description)).bytes;
  List<int> field(int type, List<int> data5) => [
    type,
    data5.length ~/ 32,
    data5.length % 32,
    ...data5,
  ];
  final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final data = <int>[
    for (var i = 6; i >= 0; i--) (ts >> (5 * i)) & 31,
    ...field(1, _a5bits(payment)),
    if (withDescriptionText)
      ...field(13, _a5bits(utf8.encode(description)))
    else
      ...field(23, _a5bits(hashDesc)),
    ...List.filled(104, 0),
  ];
  const gen = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3];
  var chk = 1;
  for (final v in [
    ...hrp.codeUnits.map((c) => c >> 5),
    0,
    ...hrp.codeUnits.map((c) => c & 31),
    ...data,
    0,
    0,
    0,
    0,
    0,
    0,
  ]) {
    final top = chk >> 25;
    chk = ((chk & 0x1ffffff) << 5) ^ v;
    for (var i = 0; i < 5; i++) {
      if (((top >> i) & 1) == 1) chk ^= gen[i];
    }
  }
  final checksum = List.generate(6, (i) => ((chk ^ 1) >> (5 * (5 - i))) & 31);
  return '$hrp'
      '1${[...data, ...checksum].map((v) => _charset[v]).join()}';
}

void main() {
  test('NIP-57: live receipt, splits, rejected request, rejections', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate(); // sender
    final beto = NostrKeys.generate(); // recipient
    final carla = NostrKeys.generate();
    final server = NostrKeys.generate(); // LNURL server
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cServer = await rt.connect();
    final cReader = await rt.connect();

    cReader.send([
      'REQ',
      'zaps',
      {
        'kinds': [9735],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    // Beto note with zap splits: Ana 2, Carla 1.
    final note = Event.create(
      beto,
      kind: 1,
      content: 'relay en Dart, zaps bienvenidos',
      tags: [
        ['zap', ana.publicKey, 'wss://relay.example.com', '2'],
        ['zap', carla.publicKey, 'wss://relay.example.com', '1'],
      ],
      createdAt: now,
    );
    expect((await publish(cBeto, note))[2], isTrue);

    // Ana zap request: 1000 millisats to Beto for the note.
    final lnurl = bech32Encode(
      'lnurl',
      utf8.encode('https://lnurl.example.com/callback'),
    );
    Event request({
      List<List<String>>? tags,
      String content = 'buen relay',
      int created = 0,
    }) => Event.create(
      ana,
      kind: 9734,
      content: content,
      tags:
          tags ??
          [
            ['relays', 'wss://relay.example.com'],
            ['amount', '1000'],
            ['lnurl', lnurl],
            ['p', beto.publicKey],
            ['e', note.id],
          ],
      createdAt: now + created,
    );
    final zapRequest = request(created: 10);
    final description = jsonEncode(zapRequest.toJson());

    // The request is not published in relays: it goes to the LNURL callback.
    final okRequest = await publish(cAna, zapRequest);
    expect(okRequest[2], isFalse, reason: '$okRequest');
    expect(okRequest[3], contains('NIP-57'));
    print('9734 in relay -> $okRequest');

    // LNURL server receipt: lnbc10n = 1000 millisats.
    final preimage = List.generate(32, (i) => i + 1);
    final invoice = _bolt11('lnbc10n', description, preimage);
    List<List<String>> tagsReceipt({
      String? bolt11,
      String? desc,
      List<List<String>>? rest,
    }) => [
      ['bolt11', bolt11 ?? invoice],
      ['description', desc ?? description],
      ...(rest ??
          [
            ['p', beto.publicKey],
            ['P', ana.publicKey],
            ['e', note.id],
            ['preimage', bytesToHex(preimage)],
          ]),
    ];
    var clock = 20;
    Event receipt({String content = '', List<List<String>>? tags}) =>
        Event.create(
          server,
          kind: 9735,
          content: content,
          tags: tags ?? tagsReceipt(),
          createdAt: now + (clock += 10),
        );

    final receiptEvent = receipt();
    expect((await publish(cServer, receiptEvent))[2], isTrue);
    final live = await cReader.next();
    expect(live[0], 'EVENT');
    expect(live[2]['id'], receiptEvent.id);
    print(
      'live receipt 9735 from ${ana.publicKey.substring(0, 8)} '
      'a ${beto.publicKey.substring(0, 8)}: $invoice',
    );
    cReader.send(['CLOSE', 'zaps']);

    // Second receipt: zaps Beto article by a tag,
    // without P or preimage, 21000 millisats (lnbc210n).
    final article = Event.create(
      beto,
      kind: 30023,
      content: '# Zaps',
      tags: [
        ['d', 'zaps'],
        ['title', 'Zaps'],
      ],
      createdAt: now + 15,
    );
    expect((await publish(cBeto, article))[2], isTrue);
    final coord = '30023:${beto.publicKey}:zaps';
    final requestArticle = request(
      created: 16,
      tags: [
        ['relays', 'wss://relay.example.com', 'wss://otro.example.com'],
        ['amount', '21000'],
        ['p', beto.publicKey],
        ['a', coord],
      ],
    );
    final descArticle = jsonEncode(requestArticle.toJson());
    final receiptArticle = Event.create(
      server,
      kind: 9735,
      content: '',
      tags: [
        ['bolt11', _bolt11('lnbc210n', descArticle, List.filled(32, 7))],
        ['description', descArticle],
        ['p', beto.publicKey],
        ['a', coord, 'wss://relay.example.com'],
      ],
      createdAt: now + 40,
    );
    expect((await publish(cServer, receiptArticle))[2], isTrue);

    // Queries: by recipient and by zapped note.
    final byP = await reqUntilEose(cReader, 'por-p', {
      'kinds': [9735],
      '#p': [beto.publicKey],
    });
    expect(
      byP.events.map((e) => e['id']),
      containsAll([receiptEvent.id, receiptArticle.id]),
    );
    final byE = await reqUntilEose(cReader, 'por-e', {
      'kinds': [9735],
      '#e': [note.id],
    });
    expect(byE.events.map((e) => e['id']), [receiptEvent.id]);
    final byA = await reqUntilEose(cReader, 'por-a', {
      'kinds': [9735],
      '#a': [coord],
    });
    expect(byA.events.map((e) => e['id']), [receiptArticle.id]);
    // The rejected request was not stored.
    final requests = await reqUntilEose(cReader, 'requests', {
      'kinds': [9734],
    });
    expect(requests.events, isEmpty);

    // Rejections: well-signed but malformed receipt.
    String descFrom(Event e) => jsonEncode(e.toJson());
    String invoiceFrom(String desc, {String hrp = 'lnbc10n'}) =>
        _bolt11(hrp, desc, preimage);
    final withoutRelays = descFrom(
      request(
        created: 100,
        tags: [
          ['amount', '1000'],
          ['p', beto.publicKey],
          ['e', note.id],
        ],
      ),
    );
    final relaysHttp = descFrom(
      request(
        created: 101,
        tags: [
          ['relays', 'https://relay.example.com'],
          ['amount', '1000'],
          ['p', beto.publicKey],
          ['e', note.id],
        ],
      ),
    );
    final amountDifferent = descFrom(
      request(
        created: 102,
        tags: [
          ['relays', 'wss://relay.example.com'],
          ['amount', '2000'],
          ['p', beto.publicKey],
          ['e', note.id],
        ],
      ),
    );
    final amountZero = descFrom(
      request(
        created: 103,
        tags: [
          ['relays', 'wss://relay.example.com'],
          ['amount', '0'],
          ['p', beto.publicKey],
          ['e', note.id],
        ],
      ),
    );
    final amountText = descFrom(
      request(
        created: 104,
        tags: [
          ['relays', 'wss://relay.example.com'],
          ['amount', 'mil'],
          ['p', beto.publicKey],
          ['e', note.id],
        ],
      ),
    );
    final lnurlBroken = descFrom(
      request(
        created: 105,
        tags: [
          ['relays', 'wss://relay.example.com'],
          ['amount', '1000'],
          ['lnurl', 'lnurl1noesbech32valido'],
          ['p', beto.publicKey],
          ['e', note.id],
        ],
      ),
    );
    final notARequest = descFrom(
      Event.create(
        ana,
        kind: 1,
        content: 'no soy zap request',
        createdAt: now + 106,
      ),
    );
    final signatureBroken = () {
      final j = zapRequest.toJson();
      j['sig'] = 'ab' * 64;
      return jsonEncode(j);
    }();
    final rejections = <(String, Event)>[
      ('content not empty', receipt(content: 'gracias')),
      (
        'sin bolt11',
        receipt(
          tags: [
            ['description', description],
            ['p', beto.publicKey],
          ],
        ),
      ),
      (
        'bolt11 duplicado',
        receipt(
          tags: [
            ['bolt11', invoice],
            ...tagsReceipt(),
          ],
        ),
      ),
      (
        'bolt11 checksum roto',
        receipt(
          tags: tagsReceipt(
            // Careful: if the invoice already ended in q, changing
            // to q left it valid (flaky 1/32).
            bolt11:
                '${invoice.substring(0, invoice.length - 1)}'
                '${invoice.endsWith('q') ? 'p' : 'q'}',
          ),
        ),
      ),
      (
        'bolt11 con d en vez de h',
        receipt(
          tags: tagsReceipt(
            bolt11: _bolt11(
              'lnbc10n',
              description,
              preimage,
              withDescriptionText: true,
            ),
          ),
        ),
      ),
      (
        'description no hashea',
        receipt(tags: tagsReceipt(desc: '$description ')),
      ),
      (
        'preimage no coincide',
        receipt(
          tags: tagsReceipt(
            rest: [
              ['p', beto.publicKey],
              ['P', ana.publicKey],
              ['e', note.id],
              ['preimage', 'cd' * 32],
            ],
          ),
        ),
      ),
      (
        'description no JSON',
        receipt(
          tags: tagsReceipt(
            bolt11: invoiceFrom('esto no es json'),
            desc: 'esto no es json',
          ),
        ),
      ),
      (
        'description no 9734',
        receipt(
          tags: tagsReceipt(
            bolt11: invoiceFrom(notARequest),
            desc: notARequest,
          ),
        ),
      ),
      (
        'request firma rota',
        receipt(
          tags: tagsReceipt(
            bolt11: invoiceFrom(signatureBroken),
            desc: signatureBroken,
          ),
        ),
      ),
      (
        'request sin relays',
        receipt(
          tags: tagsReceipt(
            bolt11: invoiceFrom(withoutRelays),
            desc: withoutRelays,
          ),
        ),
      ),
      (
        'request relays http',
        receipt(
          tags: tagsReceipt(bolt11: invoiceFrom(relaysHttp), desc: relaysHttp),
        ),
      ),
      (
        'amount distinto de la factura',
        receipt(
          tags: tagsReceipt(
            bolt11: invoiceFrom(amountDifferent),
            desc: amountDifferent,
          ),
        ),
      ),
      (
        'amount cero',
        receipt(
          tags: tagsReceipt(bolt11: invoiceFrom(amountZero), desc: amountZero),
        ),
      ),
      (
        'amount no entero',
        receipt(
          tags: tagsReceipt(bolt11: invoiceFrom(amountText), desc: amountText),
        ),
      ),
      (
        'lnurl roto',
        receipt(
          tags: tagsReceipt(
            bolt11: invoiceFrom(lnurlBroken),
            desc: lnurlBroken,
          ),
        ),
      ),
      (
        'p distinto del request',
        receipt(
          tags: tagsReceipt(
            rest: [
              ['p', carla.publicKey],
              ['e', note.id],
            ],
          ),
        ),
      ),
      (
        'P distinto del autor',
        receipt(
          tags: tagsReceipt(
            rest: [
              ['p', beto.publicKey],
              ['P', carla.publicKey],
              ['e', note.id],
            ],
          ),
        ),
      ),
      (
        'e ausente habiendo en request',
        receipt(
          tags: tagsReceipt(
            rest: [
              ['p', beto.publicKey],
            ],
          ),
        ),
      ),
      (
        'e distinto del request',
        receipt(
          tags: tagsReceipt(
            rest: [
              ['p', beto.publicKey],
              ['e', 'ef' * 32],
            ],
          ),
        ),
      ),
      (
        'a sin a en request',
        receipt(
          tags: tagsReceipt(
            rest: [
              ['p', beto.publicKey],
              ['e', note.id],
              ['a', coord],
            ],
          ),
        ),
      ),
      (
        'p roto',
        receipt(
          tags: tagsReceipt(
            rest: [
              ['p', 'xyz'],
              ['e', note.id],
            ],
          ),
        ),
      ),
      (
        'p duplicado',
        receipt(
          tags: tagsReceipt(
            rest: [
              ['p', beto.publicKey],
              ['p', beto.publicKey],
              ['e', note.id],
            ],
          ),
        ),
      ),
      (
        'preimage corto',
        receipt(
          tags: tagsReceipt(
            rest: [
              ['p', beto.publicKey],
              ['e', note.id],
              ['preimage', 'abcd'],
            ],
          ),
        ),
      ),
    ];
    for (final (name, event) in rejections) {
      final ok = await publish(cServer, event);
      expect(ok[2], isFalse, reason: '$name: $ok');
      expect(ok[3], contains('NIP-57'), reason: '$name: $ok');
    }
    print('${rejections.length} receipts rejected without storing');

    // Broken zap split tag in a regular note.
    final splitsBrokenOnes = <(String, List<List<String>>)>[
      (
        'peso cero',
        [
          ['zap', ana.publicKey, 'wss://relay.example.com', '0'],
        ],
      ),
      (
        'peso texto',
        [
          ['zap', ana.publicKey, 'wss://relay.example.com', 'mucho'],
        ],
      ),
      (
        'relay http',
        [
          ['zap', ana.publicKey, 'https://relay.example.com'],
        ],
      ),
      (
        'pubkey rota',
        [
          ['zap', 'xyz', 'wss://relay.example.com'],
        ],
      ),
      (
        'pubkey repetida',
        [
          ['zap', ana.publicKey, 'wss://relay.example.com'],
          ['zap', ana.publicKey, 'wss://otro.example.com'],
        ],
      ),
      (
        'sin relay',
        [
          ['zap', ana.publicKey],
        ],
      ),
    ];
    for (final (name, tags) in splitsBrokenOnes) {
      final event = Event.create(
        beto,
        kind: 1,
        content: 'split roto: $name',
        tags: tags,
        createdAt: now + (clock += 10),
      );
      final ok = await publish(cBeto, event);
      expect(ok[2], isFalse, reason: 'zap $name: $ok');
      expect(ok[3], contains('NIP-57'), reason: 'zap $name: $ok');
    }
    print('${splitsBrokenOnes.length} zap tags rejected without storing');

    // Nothing rejected was stored: only the 2 receipts.
    final stored = await reqUntilEose(cReader, 'guardados', {
      'kinds': [9735],
    });
    expect(stored.events.map((e) => e['id']).toSet(), {
      receiptEvent.id,
      receiptArticle.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(57));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
