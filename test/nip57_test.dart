/// Test NIP-57 zaps por WebSocket: la nota de Beto trae tags
/// `zap` de splits (Ana peso 2, Carla peso 1), Ana arma el zap
/// request kind 9734 (publicarlo en el relay se rechaza: va al
/// callback LNURL) y el servidor LNURL publica el receipt
/// kind 9735 con factura BOLT11 real en forma (bech32, campo
/// `h` = SHA-256 del description, `p` = SHA-256 del preimage,
/// monto HRP = tag amount), que llega en vivo y se consulta
/// por `#p`/`#e`; un segundo receipt zapea un artículo por
/// tag `a`, sin P ni preimage. Rechazos sin guardar: content
/// no vacío, bolt11 ausente/duplicado/checksum roto/con campo
/// `d` en vez de `h`, description que no hashea, preimage que
/// no coincide, description no JSON / no 9734 / firma rota,
/// request sin relays o con relays http, amount distinto del
/// de la factura / cero / no entero, lnurl roto, p/P/e/a del
/// receipt que no coinciden con el request, p roto/duplicado,
/// preimage corto y tag zap de split roto (peso cero, relay
/// http, pubkey repetida o rota). NIP-11 declara 57 (no 65/66).
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:ndart/bech32.dart';
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/hex.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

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

/// Factura BOLT11 de zap: HRP con monto, timestamp, campos
/// `p` (payment_hash) y `h` (description_hash) —o `d` de
/// texto si [conDescripcionTexto]— y firma de relleno (el
/// relay valida forma y hashes, no la firma Lightning).
String _bolt11(String hrp, String descripcion, List<int> preimage,
    {bool conDescripcionTexto = false}) {
  final pago = sha256.convert(preimage).bytes;
  final hashDesc = sha256.convert(utf8.encode(descripcion)).bytes;
  List<int> campo(int tipo, List<int> datos5) =>
      [tipo, datos5.length ~/ 32, datos5.length % 32, ...datos5];
  final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final datos = <int>[
    for (var i = 6; i >= 0; i--) (ts >> (5 * i)) & 31,
    ...campo(1, _a5bits(pago)),
    if (conDescripcionTexto)
      ...campo(13, _a5bits(utf8.encode(descripcion)))
    else
      ...campo(23, _a5bits(hashDesc)),
    ...List.filled(104, 0),
  ];
  const gen = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3];
  var chk = 1;
  for (final v in [
    ...hrp.codeUnits.map((c) => c >> 5),
    0,
    ...hrp.codeUnits.map((c) => c & 31),
    ...datos,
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
  return '$hrp' '1${[...datos, ...checksum].map((v) => _charset[v]).join()}';
}

void main() {
  test('NIP-57: receipt en vivo, splits, request rechazado, rechazos',
      () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final ana = NostrKeys.generate(); // remitente
    final beto = NostrKeys.generate(); // destinatario
    final carla = NostrKeys.generate();
    final servidor = NostrKeys.generate(); // servidor LNURL
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cServidor = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'zaps',
      {
        'kinds': [9735]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // Nota de Beto con zap splits: Ana 2, Carla 1.
    final nota = Event.create(beto,
        kind: 1,
        content: 'relay en Dart, zaps bienvenidos',
        tags: [
          ['zap', ana.publicKey, 'wss://relay.example.com', '2'],
          ['zap', carla.publicKey, 'wss://relay.example.com', '1'],
        ],
        createdAt: ahora);
    expect((await publicar(cBeto, nota))[2], isTrue);

    // Zap request de Ana: 1000 millisats a Beto por la nota.
    final lnurl = bech32Encode(
        'lnurl', utf8.encode('https://lnurl.example.com/callback'));
    Event request({
      List<List<String>>? tags,
      String content = 'buen relay',
      int creado = 0,
    }) =>
        Event.create(ana,
            kind: 9734,
            content: content,
            tags: tags ??
                [
                  ['relays', 'wss://relay.example.com'],
                  ['amount', '1000'],
                  ['lnurl', lnurl],
                  ['p', beto.publicKey],
                  ['e', nota.id],
                ],
            createdAt: ahora + creado);
    final pedido = request(creado: 10);
    final descripcion = jsonEncode(pedido.toJson());

    // El request no se publica en relays: va al callback LNURL.
    final okRequest = await publicar(cAna, pedido);
    expect(okRequest[2], isFalse, reason: '$okRequest');
    expect(okRequest[3], contains('NIP-57'));
    print('9734 en relay -> $okRequest');

    // Receipt del servidor LNURL: lnbc10n = 1000 millisats.
    final preimage = List.generate(32, (i) => i + 1);
    final factura = _bolt11('lnbc10n', descripcion, preimage);
    List<List<String>> tagsReceipt({
      String? bolt11,
      String? desc,
      List<List<String>>? resto,
    }) =>
        [
          ['bolt11', bolt11 ?? factura],
          ['description', desc ?? descripcion],
          ...(resto ??
              [
                ['p', beto.publicKey],
                ['P', ana.publicKey],
                ['e', nota.id],
                ['preimage', bytesToHex(preimage)],
              ]),
        ];
    var reloj = 20;
    Event receipt({
      String content = '',
      List<List<String>>? tags,
    }) =>
        Event.create(servidor,
            kind: 9735,
            content: content,
            tags: tags ?? tagsReceipt(),
            createdAt: ahora + (reloj += 10));

    final recibo = receipt();
    expect((await publicar(cServidor, recibo))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], recibo.id);
    print('en vivo receipt 9735 de ${ana.publicKey.substring(0, 8)} '
        'a ${beto.publicKey.substring(0, 8)}: $factura');
    cLector.enviar(['CLOSE', 'zaps']);

    // Segundo receipt: zapea el artículo de Beto por tag a,
    // sin P ni preimage, 21000 millisats (lnbc210n).
    final articulo = Event.create(beto,
        kind: 30023,
        content: '# Zaps',
        tags: [
          ['d', 'zaps'],
          ['title', 'Zaps'],
        ],
        createdAt: ahora + 15);
    expect((await publicar(cBeto, articulo))[2], isTrue);
    final coord = '30023:${beto.publicKey}:zaps';
    final pedidoArticulo = request(creado: 16, tags: [
      ['relays', 'wss://relay.example.com', 'wss://otro.example.com'],
      ['amount', '21000'],
      ['p', beto.publicKey],
      ['a', coord],
    ]);
    final descArticulo = jsonEncode(pedidoArticulo.toJson());
    final reciboArticulo = Event.create(servidor,
        kind: 9735,
        content: '',
        tags: [
          ['bolt11', _bolt11('lnbc210n', descArticulo, List.filled(32, 7))],
          ['description', descArticulo],
          ['p', beto.publicKey],
          ['a', coord, 'wss://relay.example.com'],
        ],
        createdAt: ahora + 40);
    expect((await publicar(cServidor, reciboArticulo))[2], isTrue);

    // Consultas: por destinatario y por nota zapeada.
    final porP = await pedir(cLector, 'por-p', {
      'kinds': [9735],
      '#p': [beto.publicKey]
    });
    expect(porP.eventos.map((e) => e['id']),
        containsAll([recibo.id, reciboArticulo.id]));
    final porE = await pedir(cLector, 'por-e', {
      'kinds': [9735],
      '#e': [nota.id]
    });
    expect(porE.eventos.map((e) => e['id']), [recibo.id]);
    final porA = await pedir(cLector, 'por-a', {
      'kinds': [9735],
      '#a': [coord]
    });
    expect(porA.eventos.map((e) => e['id']), [reciboArticulo.id]);
    // El request rechazado no quedó guardado.
    final requests = await pedir(cLector, 'requests', {
      'kinds': [9734]
    });
    expect(requests.eventos, isEmpty);

    // Rechazos: receipt bien firmado pero mal formado.
    String descDe(Event e) => jsonEncode(e.toJson());
    String facturaDe(String desc, {String hrp = 'lnbc10n'}) =>
        _bolt11(hrp, desc, preimage);
    final sinRelays = descDe(request(creado: 100, tags: [
      ['amount', '1000'],
      ['p', beto.publicKey],
      ['e', nota.id],
    ]));
    final relaysHttp = descDe(request(creado: 101, tags: [
      ['relays', 'https://relay.example.com'],
      ['amount', '1000'],
      ['p', beto.publicKey],
      ['e', nota.id],
    ]));
    final amountDistinto = descDe(request(creado: 102, tags: [
      ['relays', 'wss://relay.example.com'],
      ['amount', '2000'],
      ['p', beto.publicKey],
      ['e', nota.id],
    ]));
    final amountCero = descDe(request(creado: 103, tags: [
      ['relays', 'wss://relay.example.com'],
      ['amount', '0'],
      ['p', beto.publicKey],
      ['e', nota.id],
    ]));
    final amountTexto = descDe(request(creado: 104, tags: [
      ['relays', 'wss://relay.example.com'],
      ['amount', 'mil'],
      ['p', beto.publicKey],
      ['e', nota.id],
    ]));
    final lnurlRoto = descDe(request(creado: 105, tags: [
      ['relays', 'wss://relay.example.com'],
      ['amount', '1000'],
      ['lnurl', 'lnurl1noesbech32valido'],
      ['p', beto.publicKey],
      ['e', nota.id],
    ]));
    final noEsRequest = descDe(Event.create(ana,
        kind: 1, content: 'no soy zap request', createdAt: ahora + 106));
    final firmaRota = () {
      final j = pedido.toJson();
      j['sig'] = 'ab' * 64;
      return jsonEncode(j);
    }();
    final rechazos = <(String, Event)>[
      ('content no vacío', receipt(content: 'gracias')),
      (
        'sin bolt11',
        receipt(tags: [
          ['description', descripcion],
          ['p', beto.publicKey],
        ])
      ),
      (
        'bolt11 duplicado',
        receipt(tags: [
          ['bolt11', factura],
          ...tagsReceipt(),
        ])
      ),
      (
        'bolt11 checksum roto',
        receipt(
            tags: tagsReceipt(
                // Ojo: si la factura ya terminaba en q, cambiar
                // por q la dejaba válida (flaky 1/32).
                bolt11: '${factura.substring(0, factura.length - 1)}'
                    '${factura.endsWith('q') ? 'p' : 'q'}'))
      ),
      (
        'bolt11 con d en vez de h',
        receipt(
            tags: tagsReceipt(
                bolt11: _bolt11('lnbc10n', descripcion, preimage,
                    conDescripcionTexto: true)))
      ),
      (
        'description no hashea',
        receipt(tags: tagsReceipt(desc: '$descripcion '))
      ),
      (
        'preimage no coincide',
        receipt(
            tags: tagsReceipt(resto: [
          ['p', beto.publicKey],
          ['P', ana.publicKey],
          ['e', nota.id],
          ['preimage', 'cd' * 32],
        ]))
      ),
      (
        'description no JSON',
        receipt(
            tags: tagsReceipt(
                bolt11: facturaDe('esto no es json'), desc: 'esto no es json'))
      ),
      (
        'description no 9734',
        receipt(
            tags:
                tagsReceipt(bolt11: facturaDe(noEsRequest), desc: noEsRequest))
      ),
      (
        'request firma rota',
        receipt(
            tags: tagsReceipt(bolt11: facturaDe(firmaRota), desc: firmaRota))
      ),
      (
        'request sin relays',
        receipt(
            tags: tagsReceipt(bolt11: facturaDe(sinRelays), desc: sinRelays))
      ),
      (
        'request relays http',
        receipt(
            tags: tagsReceipt(bolt11: facturaDe(relaysHttp), desc: relaysHttp))
      ),
      (
        'amount distinto de la factura',
        receipt(
            tags: tagsReceipt(
                bolt11: facturaDe(amountDistinto), desc: amountDistinto))
      ),
      (
        'amount cero',
        receipt(
            tags: tagsReceipt(bolt11: facturaDe(amountCero), desc: amountCero))
      ),
      (
        'amount no entero',
        receipt(
            tags:
                tagsReceipt(bolt11: facturaDe(amountTexto), desc: amountTexto))
      ),
      (
        'lnurl roto',
        receipt(
            tags: tagsReceipt(bolt11: facturaDe(lnurlRoto), desc: lnurlRoto))
      ),
      (
        'p distinto del request',
        receipt(
            tags: tagsReceipt(resto: [
          ['p', carla.publicKey],
          ['e', nota.id],
        ]))
      ),
      (
        'P distinto del autor',
        receipt(
            tags: tagsReceipt(resto: [
          ['p', beto.publicKey],
          ['P', carla.publicKey],
          ['e', nota.id],
        ]))
      ),
      (
        'e ausente habiendo en request',
        receipt(
            tags: tagsReceipt(resto: [
          ['p', beto.publicKey],
        ]))
      ),
      (
        'e distinto del request',
        receipt(
            tags: tagsReceipt(resto: [
          ['p', beto.publicKey],
          ['e', 'ef' * 32],
        ]))
      ),
      (
        'a sin a en request',
        receipt(
            tags: tagsReceipt(resto: [
          ['p', beto.publicKey],
          ['e', nota.id],
          ['a', coord],
        ]))
      ),
      (
        'p roto',
        receipt(
            tags: tagsReceipt(resto: [
          ['p', 'xyz'],
          ['e', nota.id],
        ]))
      ),
      (
        'p duplicado',
        receipt(
            tags: tagsReceipt(resto: [
          ['p', beto.publicKey],
          ['p', beto.publicKey],
          ['e', nota.id],
        ]))
      ),
      (
        'preimage corto',
        receipt(
            tags: tagsReceipt(resto: [
          ['p', beto.publicKey],
          ['e', nota.id],
          ['preimage', 'abcd'],
        ]))
      ),
    ];
    for (final (nombre, evento) in rechazos) {
      final ok = await publicar(cServidor, evento);
      expect(ok[2], isFalse, reason: '$nombre: $ok');
      expect(ok[3], contains('NIP-57'), reason: '$nombre: $ok');
    }
    print('${rechazos.length} receipts rechazados sin guardar');

    // Tag zap de split roto en una nota común.
    final splitsRotos = <(String, List<List<String>>)>[
      (
        'peso cero',
        [
          ['zap', ana.publicKey, 'wss://relay.example.com', '0']
        ]
      ),
      (
        'peso texto',
        [
          ['zap', ana.publicKey, 'wss://relay.example.com', 'mucho']
        ]
      ),
      (
        'relay http',
        [
          ['zap', ana.publicKey, 'https://relay.example.com']
        ]
      ),
      (
        'pubkey rota',
        [
          ['zap', 'xyz', 'wss://relay.example.com']
        ]
      ),
      (
        'pubkey repetida',
        [
          ['zap', ana.publicKey, 'wss://relay.example.com'],
          ['zap', ana.publicKey, 'wss://otro.example.com'],
        ]
      ),
      (
        'sin relay',
        [
          ['zap', ana.publicKey]
        ]
      ),
    ];
    for (final (nombre, tags) in splitsRotos) {
      final evento = Event.create(beto,
          kind: 1,
          content: 'split roto: $nombre',
          tags: tags,
          createdAt: ahora + (reloj += 10));
      final ok = await publicar(cBeto, evento);
      expect(ok[2], isFalse, reason: 'zap $nombre: $ok');
      expect(ok[3], contains('NIP-57'), reason: 'zap $nombre: $ok');
    }
    print('${splitsRotos.length} tags zap rechazados sin guardar');

    // Nada de lo rechazado quedó guardado: solo los 2 receipts.
    final guardados = await pedir(cLector, 'guardados', {
      'kinds': [9735]
    });
    expect(guardados.eventos.map((e) => e['id']).toSet(),
        {recibo.id, reciboArticulo.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(57));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
