/// Test NIP-90 por WebSocket: Data Vending Machines (pedido
/// 5001 con i/param/output/bid/relays/p, feedback 7000
/// processing y payment-required con amount+bolt11, resultado
/// 6001 = pedido+1000 con e/p/request firmado coherente e i
/// original, pedido encadenado con i job/event/url, pedido y
/// resultado cifrados sin filtrar i/param en claro), en vivo
/// y por REQ `#e`/`#p`. Rechazos sin guardar: i sin tipo o
/// con tipo/url/id malos, output no MIME o duplicado, param
/// sin valor, bid no entero, relays no ws o repetido, p no
/// hex o repetido, content sin cifrar, cifrado sin p / con
/// i en claro / payload malo, encrypted con elementos,
/// resultado sin e/p, dos p, request no JSON / kind que no
/// es pedido+1000 / id que no coincide, amount cero o
/// bolt11 malo, resultado vacío o cifrado con i, feedback
/// sin status, status desconocido y payment-required sin
/// amount. NIP-11 declara 90 (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

String _payloadNip04() =>
    '${base64Encode(List.filled(32, 7))}?iv=${base64Encode(List.filled(16, 3))}';

void main() {
  test('NIP-90: DVM pedido/feedback/resultado', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate(); // cliente
    final beto = NostrKeys.generate(); // proveedor
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [5001, 5002, 5003, 6001, 6003, 7000]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    final validos = <Event>[];
    Future<void> publicaValido(
        dynamic cliente, Event ev, String nombre) async {
      final ok = await publicar(cliente, ev);
      expect(ok[2], isTrue, reason: '$nombre: $ok');
      final m = await cLector.siguiente();
      expect(m[0], 'EVENT', reason: nombre);
      expect(m[2]['id'], ev.id, reason: nombre);
      validos.add(ev);
      print('en vivo $nombre');
    }

    // Pedido de resumen 5001 con todas las formas de tag.
    final pedido = Event.create(ana,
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
        createdAt: ahora);
    await publicaValido(cAna, pedido, 'pedido 5001 completo');

    // Feedback processing y payment-required con amount.
    await publicaValido(
        cBeto,
        Event.create(beto,
            kind: 7000,
            content: '',
            tags: [
              ['status', 'processing'],
              ['e', pedido.id, rt.url],
              ['p', ana.publicKey],
            ],
            createdAt: ahora + 1),
        'feedback processing');
    await publicaValido(
        cBeto,
        Event.create(beto,
            kind: 7000,
            content: '',
            tags: [
              ['status', 'payment-required', 'pagá para seguir'],
              ['amount', '10000', 'lnbc100n1p0exampleinvoice'],
              ['e', pedido.id],
              ['p', ana.publicKey],
            ],
            createdAt: ahora + 2),
        'feedback payment-required');

    // Resultado 6001 = 5001+1000 con request firmado.
    final resultado = Event.create(beto,
        kind: 6001,
        content: 'Resumen en una línea.',
        tags: [
          ['request', jsonEncode(pedido.toJson())],
          ['e', pedido.id, rt.url],
          ['i', 'https://example.com/articulo', 'url'],
          ['p', ana.publicKey],
          ['amount', '10000'],
        ],
        createdAt: ahora + 3);
    await publicaValido(cBeto, resultado, 'resultado 6001 con request');

    // Pedido encadenado: entrada job al resultado anterior y
    // entrada event a otro evento.
    await publicaValido(
        cAna,
        Event.create(ana,
            kind: 5002,
            content: '',
            tags: [
              ['i', resultado.id, 'job', rt.url],
              ['i', pedido.id, 'event', rt.url, 'original'],
              ['param', 'target-lang', 'en'],
            ],
            createdAt: ahora + 4),
        'pedido 5002 encadenado job/event');

    // Pedido cifrado: payload en content, p al proveedor, sin
    // i/param en claro. Resultado cifrado sin i.
    final pedidoCifrado = Event.create(ana,
        kind: 5003,
        content: _payloadNip04(),
        tags: [
          ['p', beto.publicKey],
          ['encrypted'],
        ],
        createdAt: ahora + 5);
    await publicaValido(cAna, pedidoCifrado, 'pedido 5003 cifrado');
    await publicaValido(
        cBeto,
        Event.create(beto,
            kind: 6003,
            content: _payloadNip04(),
            tags: [
              ['e', pedidoCifrado.id],
              ['p', ana.publicKey],
              ['encrypted'],
            ],
            createdAt: ahora + 6),
        'resultado 6003 cifrado');
    cLector.enviar(['CLOSE', 'vivo']);

    var r = await pedir(cLector, 'q1', {
      'kinds': [5001, 5002, 5003, 6001, 6003, 7000]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        validos.map((e) => e.id).toSet());
    // Por #e al pedido: los dos feedback y el resultado.
    r = await pedir(cLector, 'q2', {
      '#e': [pedido.id]
    });
    expect(r.eventos.map((e) => e['kind']).toSet(), {6001, 7000});
    expect(r.eventos, hasLength(3));
    // Por #p al proveedor: pedidos dirigidos a él.
    r = await pedir(cLector, 'q3', {
      '#p': [beto.publicKey]
    });
    expect(r.eventos.map((e) => e['kind']).toSet(), {5001, 5003});
    print('REQ DVM: ${validos.length}; #e pedido 3; #p proveedor 2');

    // Rechazos: (nombre, kind, content, tags).
    final ePedido = ['e', pedido.id];
    final pAna = ['p', ana.publicKey];
    final invalidos = <(String, int, String, List<List<String>>)>[
      (
        'i sin tipo',
        5001,
        '',
        [
          ['i', 'hola']
        ]
      ),
      (
        'i tipo desconocido',
        5001,
        '',
        [
          ['i', 'hola', 'archivo']
        ]
      ),
      (
        'i url no es URL',
        5001,
        '',
        [
          ['i', 'no-es-url', 'url']
        ]
      ),
      (
        'i event no hex',
        5001,
        '',
        [
          ['i', 'xyz', 'event']
        ]
      ),
      (
        'i job relay no ws',
        5001,
        '',
        [
          ['i', pedido.id, 'job', 'https://example.com']
        ]
      ),
      (
        'output no MIME',
        5001,
        '',
        [
          ['output', 'texto']
        ]
      ),
      (
        'output duplicado',
        5001,
        '',
        [
          ['output', 'text/plain'],
          ['output', 'application/json'],
        ]
      ),
      (
        'param sin valor',
        5001,
        '',
        [
          ['param', 'lang']
        ]
      ),
      (
        'bid decimal',
        5001,
        '',
        [
          ['bid', '10.5']
        ]
      ),
      (
        'bid negativo',
        5001,
        '',
        [
          ['bid', '-100']
        ]
      ),
      (
        'relays no ws',
        5001,
        '',
        [
          ['relays', 'https://relay.example.com']
        ]
      ),
      (
        'relays repetido',
        5001,
        '',
        [
          ['relays', 'wss://relay.example.com', 'wss://relay.example.com']
        ]
      ),
      (
        'p no hex',
        5001,
        '',
        [
          ['p', 'beto']
        ]
      ),
      (
        'p repetido',
        5001,
        '',
        [
          ['p', beto.publicKey],
          ['p', beto.publicKey],
        ]
      ),
      ('content sin cifrar', 5001, 'resumí esto', []),
      (
        'cifrado sin p',
        5001,
        _payloadNip04(),
        [
          ['encrypted']
        ]
      ),
      (
        'cifrado con i en claro',
        5001,
        _payloadNip04(),
        [
          ['p', beto.publicKey],
          ['encrypted'],
          ['i', 'secreto', 'text'],
        ]
      ),
      (
        'cifrado payload malo',
        5001,
        'no-es-payload',
        [
          ['p', beto.publicKey],
          ['encrypted'],
        ]
      ),
      (
        'encrypted con elemento',
        5001,
        _payloadNip04(),
        [
          ['p', beto.publicKey],
          ['encrypted', 'si'],
        ]
      ),
      ('resultado sin e', 6001, 'ok', [pAna]),
      (
        'resultado e no hex',
        6001,
        'ok',
        [
          ['e', 'xyz'],
          pAna,
        ]
      ),
      ('resultado sin p', 6001, 'ok', [ePedido]),
      (
        'resultado dos p',
        6001,
        'ok',
        [
          ePedido,
          pAna,
          ['p', beto.publicKey],
        ]
      ),
      (
        'request no JSON',
        6001,
        'ok',
        [
          ['request', 'no-json'],
          ePedido,
          pAna,
        ]
      ),
      (
        'request kind no es +1000',
        6002,
        'ok',
        [
          ['request', jsonEncode(pedido.toJson())],
          ePedido,
          pAna,
        ]
      ),
      (
        'request id no coincide',
        6001,
        'ok',
        [
          ['request', jsonEncode(pedido.toJson())],
          ['e', 'a' * 64],
          pAna,
        ]
      ),
      (
        'amount cero',
        6001,
        'ok',
        [
          ePedido,
          pAna,
          ['amount', '0'],
        ]
      ),
      (
        'amount bolt11 malo',
        6001,
        'ok',
        [
          ePedido,
          pAna,
          ['amount', '1000', 'factura'],
        ]
      ),
      ('resultado vacío', 6001, '', [ePedido, pAna]),
      (
        'resultado cifrado con i',
        6001,
        _payloadNip04(),
        [
          ePedido,
          pAna,
          ['encrypted'],
          ['i', 'secreto'],
        ]
      ),
      ('feedback sin status', 7000, '', [ePedido, pAna]),
      (
        'feedback status desconocido',
        7000,
        '',
        [
          ['status', 'casi'],
          ePedido,
          pAna,
        ]
      ),
      (
        'payment-required sin amount',
        7000,
        '',
        [
          ['status', 'payment-required'],
          ePedido,
          pAna,
        ]
      ),
      (
        'feedback sin e',
        7000,
        '',
        [
          ['status', 'processing'],
          pAna,
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, kind, content, tags) = invalidos[i];
      final ev = Event.create(beto,
          kind: kind, content: content, tags: tags, createdAt: ahora + 100 + i);
      final ok = await publicar(cBeto, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-90'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q4', {
      'kinds': [5001, 5002, 5003, 6001, 6002, 6003, 7000]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        validos.map((e) => e.id).toSet());
    print('guardados solo los ${validos.length} válidos');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(90));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
