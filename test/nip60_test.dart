/// Test NIP-60 billetera Cashu por WebSocket: Ana cifra a su
/// propia clave (NIP-44 real) la billetera 17375 (privkey de
/// billetera + dos mint adentro), un token 7375 con proofs de
/// la spec, historial 7376 con e redeemed público y un quote
/// 7374 con mint+expiration. Llega en vivo, se pide por
/// authors+kinds como manda la spec y lo servido descifra a lo
/// cifrado. La billetera se reemplaza (17375 reemplazable) y
/// una versión vieja no pisa la nueva; gastar borra el token
/// con kind 5 + k 7375 y la tumba impide que resucite.
/// Rechazos sin guardar: content en texto plano en los cuatro
/// kinds, tag privkey/mint público en 17375, tag mint en 7375,
/// e created/destroyed público o redeemed mal formado en 7376,
/// quote sin mint / mint no http(s) / mint repetido / sin
/// expiration / con tag que filtra. NIP-11 declara 60 (no
/// 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-60: billetera 17375, token 7375, historial 7376, quote 7374',
      () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cLector = await rt.conectar();

    String cifrar(String texto) =>
        cifrarParaNip44(texto, ana.privateKey, ana.publicKey);

    cLector.enviar([
      'REQ',
      'cashu',
      {
        'kinds': [17375, 7375, 7376, 7374]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // Billetera de la spec: privkey + mints adentro del cifrado.
    final billeteraJson = jsonEncode([
      ['privkey', 'ab' * 32],
      ['mint', 'https://mint1.example.com'],
      ['mint', 'https://mint2.example.com'],
    ]);
    final billetera = Event.create(ana,
        kind: 17375, content: cifrar(billeteraJson), createdAt: ahora);
    expect((await publicar(cAna, billetera))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect((vivo[2] as Map)['id'], billetera.id);
    // Lo difundido es cifrado: la privkey no viaja en claro.
    expect((vivo[2] as Map)['content'], isNot(contains('ab' * 32)));

    // Token con el proof de ejemplo de la spec.
    final tokenJson = jsonEncode({
      'mint': 'https://stablenut.example.com',
      'unit': 'sat',
      'proofs': [
        {
          'id': '005c2502034d4f12',
          'amount': 1,
          'secret': 'z+zyxAVLRqN9lEjxuNPSyRJzEstbl69Jc1vtimvtkPg=',
          'C': '0241d98a8197ef238a192d47edf191a9de78b657308937b4f7dd0aa'
              '53beae72c46',
        }
      ],
      'del': ['cd' * 32],
    });
    final token = Event.create(ana,
        kind: 7375, content: cifrar(tokenJson), createdAt: ahora + 1);
    expect((await publicar(cAna, token))[2], isTrue);
    expect(((await cLector.siguiente())[2] as Map)['id'], token.id);

    // Historial: direction/amount/e created adentro, e redeemed
    // público (el nutzap cobrado, id inventado pero hex64).
    final nutzapId = 'ef' * 32;
    final historial = Event.create(ana,
        kind: 7376,
        content: cifrar(jsonEncode([
          ['direction', 'in'],
          ['amount', '1'],
          ['unit', 'sat'],
          ['e', token.id, '', 'created'],
        ])),
        tags: [
          ['e', nutzapId, 'wss://relay.example.com', 'redeemed']
        ],
        createdAt: ahora + 2);
    expect((await publicar(cAna, historial))[2], isTrue);
    expect(((await cLector.siguiente())[2] as Map)['id'], historial.id);

    // Quote pendiente con mint + expiration a 2 semanas.
    final quote = Event.create(ana,
        kind: 7374,
        content: cifrar('quote-id-de-ejemplo'),
        tags: [
          ['expiration', '${ahora + 14 * 24 * 3600}'],
          ['mint', 'https://mint1.example.com'],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cAna, quote))[2], isTrue);
    expect(((await cLector.siguiente())[2] as Map)['id'], quote.id);
    cLector.enviar(['CLOSE', 'cashu']);

    // Flujo de la spec: authors + kinds, sin AUTH. Lo servido
    // descifra con la clave de Ana a lo que cifró.
    final pedido = await pedir(cAna, 'mi-billetera', {
      'kinds': [17375, 7375],
      'authors': [ana.publicKey],
    });
    expect(pedido.eventos.map((e) => e['id']),
        containsAll([billetera.id, token.id]));
    final servida = pedido.eventos.firstWhere((e) => e['id'] == billetera.id);
    expect(
        descifrarDeNip44(
            servida['content'] as String, ana.privateKey, ana.publicKey),
        billeteraJson);

    // El e redeemed público se filtra por #e.
    final porRedeemed = await pedir(cAna, 'redeemed', {
      'kinds': [7376],
      '#e': [nutzapId],
    });
    expect(porRedeemed.eventos.single['id'], historial.id);

    // Reemplazo de billetera: la nueva pisa, la vieja tardía no.
    final billetera2 = Event.create(ana,
        kind: 17375,
        content: cifrar(jsonEncode([
          ['privkey', 'ab' * 32],
          ['mint', 'https://mint3.example.com'],
        ])),
        createdAt: ahora + 10);
    expect((await publicar(cAna, billetera2))[2], isTrue);
    final vieja = Event.create(ana,
        kind: 17375, content: cifrar(billeteraJson), createdAt: ahora + 5);
    final okVieja = await publicar(cAna, vieja);
    expect(okVieja[2], isTrue);
    expect(okVieja[3], contains('duplicate'));
    final trasReemplazo = await pedir(cAna, 'billetera-actual', {
      'kinds': [17375],
      'authors': [ana.publicKey],
    });
    expect(trasReemplazo.eventos.single['id'], billetera2.id);

    // Gastar: kind 5 con k 7375 borra el token y no resucita.
    final borrado = Event.create(ana,
        kind: 5,
        content: '',
        tags: [
          ['e', token.id],
          ['k', '7375'],
        ],
        createdAt: ahora + 20);
    expect((await publicar(cAna, borrado))[2], isTrue);
    final trasGasto = await pedir(cAna, 'tokens', {
      'kinds': [7375],
      'authors': [ana.publicKey],
    });
    expect(trasGasto.eventos, isEmpty);
    final okZombie = await publicar(cAna, token);
    expect(okZombie[2], isFalse);
    expect(okZombie[3], contains('NIP-09'));

    // Rechazos: forma rota no entra ni se guarda.
    final cifrado = cifrar('lo que sea');
    final rechazos = <(int, String, List<List<String>>)>[
      // Texto plano en los cuatro kinds (privkey/proofs en claro).
      (17375, billeteraJson, []),
      (7375, tokenJson, []),
      (7376, '[["direction","out"],["amount","4"]]', []),
      (
        7374,
        'quote-id-en-claro',
        [
          ['expiration', '${ahora + 3600}'],
          ['mint', 'https://mint1.example.com'],
        ]
      ),
      // Tags públicos que filtran lo cifrado.
      (
        17375,
        cifrado,
        [
          ['privkey', 'ab' * 32]
        ]
      ),
      (
        17375,
        cifrado,
        [
          ['mint', 'https://mint1.example.com']
        ]
      ),
      (
        7375,
        cifrado,
        [
          ['mint', 'https://mint1.example.com']
        ]
      ),
      (
        7376,
        cifrado,
        [
          ['e', token.id, '', 'created']
        ]
      ),
      (
        7376,
        cifrado,
        [
          ['e', token.id, '', 'destroyed']
        ]
      ),
      (
        7376,
        cifrado,
        [
          ['direction', 'out']
        ]
      ),
      // e redeemed mal formado: sin marca, id no hex, hint http.
      (
        7376,
        cifrado,
        [
          ['e', nutzapId]
        ]
      ),
      (
        7376,
        cifrado,
        [
          ['e', 'no-hex', '', 'redeemed']
        ]
      ),
      (
        7376,
        cifrado,
        [
          ['e', nutzapId, 'https://relay.example.com', 'redeemed']
        ]
      ),
      // Quote: sin mint, mint no http(s), mint repetido, sin
      // expiration, tag que filtra el quote-id.
      (
        7374,
        cifrado,
        [
          ['expiration', '${ahora + 3600}']
        ]
      ),
      (
        7374,
        cifrado,
        [
          ['expiration', '${ahora + 3600}'],
          ['mint', 'ftp://mint.example.com'],
        ]
      ),
      (
        7374,
        cifrado,
        [
          ['expiration', '${ahora + 3600}'],
          ['mint', 'https://mint1.example.com'],
          ['mint', 'https://mint2.example.com'],
        ]
      ),
      (
        7374,
        cifrado,
        [
          ['mint', 'https://mint1.example.com']
        ]
      ),
      (
        7374,
        cifrado,
        [
          ['expiration', '${ahora + 3600}'],
          ['mint', 'https://mint1.example.com'],
          ['quote', 'quote-id-en-claro'],
        ]
      ),
    ];
    for (var i = 0; i < rechazos.length; i++) {
      final (kind, content, tags) = rechazos[i];
      final e = Event.create(ana,
          kind: kind, content: content, tags: tags, createdAt: ahora + 30 + i);
      final ok = await publicar(cAna, e);
      expect(ok[2], isFalse, reason: 'rechazo $i kind $kind: $ok');
      expect(ok[3], contains('NIP-60'), reason: 'rechazo $i: $ok');
    }
    // Nada de lo rechazado quedó guardado: quedan billetera2,
    // historial y quote.
    final quedan = await pedir(cAna, 'quedan', {
      'kinds': [17375, 7375, 7376, 7374],
      'authors': [ana.publicKey],
    });
    expect(quedan.eventos.map((e) => e['id']),
        containsAll([billetera2.id, historial.id, quote.id]));
    expect(quedan.eventos, hasLength(3));

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(60));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
