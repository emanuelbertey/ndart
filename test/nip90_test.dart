// NIP-90 test over WebSocket: Data Vending Machines (request
// 5001 with i/param/output/bid/relays/p, feedback 7000
// processing and payment-required with amount+bolt11, result
// 6001 = request+1000 with coherent signed e/p/request and original
// i, chained request with i job/event/url, encrypted request and
// result without leaking i/param in clear), live
// and by REQ `#e`/`#p`. Rejections without storing: i without type or
// with bad type/url/id, non-MIME or duplicate output, param
// without value, non-integer bid, non-ws or repeated relays, non-hex
// or repeated p, unencrypted content, encrypted without p / with
// i in clear / bad payload, encrypted with elements,
// result without e/p, two p, non-JSON request / kind that is not
// request+1000 / non-matching id, zero amount or
// bad bolt11, empty result or encrypted with i, feedback
// without status, unknown status and payment-required without
// amount. NIP-11 declares 90 (not 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

String _payloadNip04() =>
    '${base64Encode(List.filled(32, 7))}?iv=${base64Encode(List.filled(16, 3))}';

void main() {
  test('NIP-90: DVM request/feedback/result', () async {
    final rt = await start();
    addTearDown(rt.close);
    final ana = NostrKeys.generate(); // client
    final beto = NostrKeys.generate(); // provider
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.connect();
    final cBeto = await rt.connect();
    final cReader = await rt.connect();

    cReader.send([
      'REQ',
      'vivo',
      {
        'kinds': [5001, 5002, 5003, 6001, 6003, 7000],
      },
    ]);
    expect((await cReader.next())[0], 'EOSE');

    final valid = <Event>[];
    Future<void> publicValid(dynamic client, Event ev, String name) async {
      final ok = await publish(client, ev);
      expect(ok[2], isTrue, reason: '$name: $ok');
      final m = await cReader.next();
      expect(m[0], 'EVENT', reason: name);
      expect(m[2]['id'], ev.id, reason: name);
      valid.add(ev);
      print('live $name');
    }

    // Summarization request 5001 with every tag shape.
    final request = Event.create(
      ana,
      kind: 5001,
      content: '',
      tags: [
        ['i', 'https://example.com/articulo', 'url'],
        ['i', 'resumilo en una línea', 'text', '', 'instruccion'],
        ['output', 'text/plain'],
        ['param', 'lang', 'es'],
        ['bid', '21000'],
        ['relays', 'wss://relay.example.com', rt.url],
        ['p', beto.publicKey],
        ['t', 'bitcoin'],
      ],
      createdAt: now,
    );
    await publicValid(cAna, request, 'pedido 5001 completo');

    // Feedback processing and payment-required with amount.
    await publicValid(
      cBeto,
      Event.create(
        beto,
        kind: 7000,
        content: '',
        tags: [
          ['status', 'processing'],
          ['e', request.id, rt.url],
          ['p', ana.publicKey],
        ],
        createdAt: now + 1,
      ),
      'feedback processing',
    );
    await publicValid(
      cBeto,
      Event.create(
        beto,
        kind: 7000,
        content: '',
        tags: [
          ['status', 'payment-required', 'pagá para seguir'],
          ['amount', '10000', 'lnbc100n1p0exampleinvoice'],
          ['e', request.id],
          ['p', ana.publicKey],
        ],
        createdAt: now + 2,
      ),
      'feedback payment-required',
    );

    // Result 6001 = 5001+1000 with signed request.
    final outcome = Event.create(
      beto,
      kind: 6001,
      content: 'Resumen en una línea.',
      tags: [
        ['request', jsonEncode(request.toJson())],
        ['e', request.id, rt.url],
        ['i', 'https://example.com/articulo', 'url'],
        ['p', ana.publicKey],
        ['amount', '10000'],
      ],
      createdAt: now + 3,
    );
    await publicValid(cBeto, outcome, 'resultado 6001 con request');

    // Chained request: job input to the previous result and
    // event input to another event.
    await publicValid(
      cAna,
      Event.create(
        ana,
        kind: 5002,
        content: '',
        tags: [
          ['i', outcome.id, 'job', rt.url],
          ['i', request.id, 'event', rt.url, 'original'],
          ['param', 'target-lang', 'en'],
        ],
        createdAt: now + 4,
      ),
      'pedido 5002 encadenado job/event',
    );

    // Encrypted request: payload in content, p to the provider, without
    // i/param in clear. Encrypted result without i.
    final requestEncrypted = Event.create(
      ana,
      kind: 5003,
      content: _payloadNip04(),
      tags: [
        ['p', beto.publicKey],
        ['encrypted'],
      ],
      createdAt: now + 5,
    );
    await publicValid(cAna, requestEncrypted, 'pedido 5003 cifrado');
    await publicValid(
      cBeto,
      Event.create(
        beto,
        kind: 6003,
        content: _payloadNip04(),
        tags: [
          ['e', requestEncrypted.id],
          ['p', ana.publicKey],
          ['encrypted'],
        ],
        createdAt: now + 6,
      ),
      'resultado 6003 cifrado',
    );
    cReader.send(['CLOSE', 'vivo']);

    var r = await reqUntilEose(cReader, 'q1', {
      'kinds': [5001, 5002, 5003, 6001, 6003, 7000],
    });
    expect(
      r.events.map((e) => e['id']).toSet(),
      valid.map((e) => e.id).toSet(),
    );
    // By #e to the request: the two feedback and the result.
    r = await reqUntilEose(cReader, 'q2', {
      '#e': [request.id],
    });
    expect(r.events.map((e) => e['kind']).toSet(), {6001, 7000});
    expect(r.events, hasLength(3));
    // By #p to the provider: requests directed to him.
    r = await reqUntilEose(cReader, 'q3', {
      '#p': [beto.publicKey],
    });
    expect(r.events.map((e) => e['kind']).toSet(), {5001, 5003});
    print('REQ DVM: ${valid.length}; #e request 3; #p provider 2');

    // Rejections: (name, kind, content, tags).
    final eRequest = ['e', request.id];
    final pAna = ['p', ana.publicKey];
    final invalid = <(String, int, String, List<List<String>>)>[
      (
        'i sin tipo',
        5001,
        '',
        [
          ['i', 'hola'],
        ],
      ),
      (
        'i tipo desconocido',
        5001,
        '',
        [
          ['i', 'hola', 'archivo'],
        ],
      ),
      (
        'i url no es URL',
        5001,
        '',
        [
          ['i', 'no-es-url', 'url'],
        ],
      ),
      (
        'i event no hex',
        5001,
        '',
        [
          ['i', 'xyz', 'event'],
        ],
      ),
      (
        'i job relay no ws',
        5001,
        '',
        [
          ['i', request.id, 'job', 'https://example.com'],
        ],
      ),
      (
        'output no MIME',
        5001,
        '',
        [
          ['output', 'texto'],
        ],
      ),
      (
        'output duplicado',
        5001,
        '',
        [
          ['output', 'text/plain'],
          ['output', 'application/json'],
        ],
      ),
      (
        'param sin valor',
        5001,
        '',
        [
          ['param', 'lang'],
        ],
      ),
      (
        'bid decimal',
        5001,
        '',
        [
          ['bid', '10.5'],
        ],
      ),
      (
        'bid negativo',
        5001,
        '',
        [
          ['bid', '-100'],
        ],
      ),
      (
        'relays no ws',
        5001,
        '',
        [
          ['relays', 'https://relay.example.com'],
        ],
      ),
      (
        'relays repetido',
        5001,
        '',
        [
          ['relays', 'wss://relay.example.com', 'wss://relay.example.com'],
        ],
      ),
      (
        'p no hex',
        5001,
        '',
        [
          ['p', 'beto'],
        ],
      ),
      (
        'p repetido',
        5001,
        '',
        [
          ['p', beto.publicKey],
          ['p', beto.publicKey],
        ],
      ),
      ('unencrypted content', 5001, 'resumí esto', []),
      (
        'cifrado sin p',
        5001,
        _payloadNip04(),
        [
          ['encrypted'],
        ],
      ),
      (
        'cifrado con i en claro',
        5001,
        _payloadNip04(),
        [
          ['p', beto.publicKey],
          ['encrypted'],
          ['i', 'secreto', 'text'],
        ],
      ),
      (
        'cifrado payload malo',
        5001,
        'no-es-payload',
        [
          ['p', beto.publicKey],
          ['encrypted'],
        ],
      ),
      (
        'encrypted con elemento',
        5001,
        _payloadNip04(),
        [
          ['p', beto.publicKey],
          ['encrypted', 'si'],
        ],
      ),
      ('result without e', 6001, 'ok', [pAna]),
      (
        'resultado e no hex',
        6001,
        'ok',
        [
          ['e', 'xyz'],
          pAna,
        ],
      ),
      ('result without p', 6001, 'ok', [eRequest]),
      (
        'resultado dos p',
        6001,
        'ok',
        [
          eRequest,
          pAna,
          ['p', beto.publicKey],
        ],
      ),
      (
        'request no JSON',
        6001,
        'ok',
        [
          ['request', 'no-json'],
          eRequest,
          pAna,
        ],
      ),
      (
        'request kind no es +1000',
        6002,
        'ok',
        [
          ['request', jsonEncode(request.toJson())],
          eRequest,
          pAna,
        ],
      ),
      (
        'request id no coincide',
        6001,
        'ok',
        [
          ['request', jsonEncode(request.toJson())],
          ['e', 'a' * 64],
          pAna,
        ],
      ),
      (
        'amount cero',
        6001,
        'ok',
        [
          eRequest,
          pAna,
          ['amount', '0'],
        ],
      ),
      (
        'amount bolt11 malo',
        6001,
        'ok',
        [
          eRequest,
          pAna,
          ['amount', '1000', 'factura'],
        ],
      ),
      ('empty result', 6001, '', [eRequest, pAna]),
      (
        'resultado cifrado con i',
        6001,
        _payloadNip04(),
        [
          eRequest,
          pAna,
          ['encrypted'],
          ['i', 'secreto'],
        ],
      ),
      ('feedback without status', 7000, '', [eRequest, pAna]),
      (
        'feedback status desconocido',
        7000,
        '',
        [
          ['status', 'casi'],
          eRequest,
          pAna,
        ],
      ),
      (
        'payment-required sin amount',
        7000,
        '',
        [
          ['status', 'payment-required'],
          eRequest,
          pAna,
        ],
      ),
      (
        'feedback sin e',
        7000,
        '',
        [
          ['status', 'processing'],
          pAna,
        ],
      ),
    ];
    for (var i = 0; i < invalid.length; i++) {
      final (name, kind, content, tags) = invalid[i];
      final ev = Event.create(
        beto,
        kind: kind,
        content: content,
        tags: tags,
        createdAt: now + 100 + i,
      );
      final ok = await publish(cBeto, ev);
      expect(ok[2], isFalse, reason: name);
      expect(ok[3], contains('NIP-90'), reason: name);
      print('rejection $name: ${ok[3]}');
    }

    r = await reqUntilEose(cReader, 'q4', {
      'kinds': [5001, 5002, 5003, 6001, 6002, 6003, 7000],
    });
    expect(
      r.events.map((e) => e['id']).toSet(),
      valid.map((e) => e.id).toSet(),
    );
    print('only the ${valid.length} valid ones stored');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(90));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
