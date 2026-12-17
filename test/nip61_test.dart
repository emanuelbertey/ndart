/// Test NIP-61 nutzaps por WebSocket: Beto publica su info
/// 10019 (relays, mints con unidades, pubkey P2PK de billetera
/// distinta de su identidad), Ana le nutzapea una nota con dos
/// proofs P2PK lockeados a esa clave (uno con dleq) y otro
/// nutzap a un artículo por coordenada `a`; llega en vivo, se
/// pide como manda la spec (`#p` + `#u`), la info se reemplaza
/// (con pubkey ya prefijada `02`) sin que la vieja pise, y el
/// cobro queda en historial 7376 con `e` redeemed + `p` de la
/// emisora. Rechazos sin guardar: info sin relay/mint/pubkey,
/// pubkey = identidad, mint/relay repetidos o con esquema
/// ajeno, unidad en mayúscula; nutzap sin proof, proof sin
/// lock P2PK / data sin `02` / nonce, amount, id, C o dleq mal
/// formados, campo witness, locks mezclados, proof repetido,
/// sin `u`/`p`, `u`/`p`/`unit`/`e` duplicados, `k` sin `e`/`a`
/// o que no coincide con la coordenada, `a` a kind regular; y
/// `p` en 7376 sin redeemed o no hex. NIP-11 declara 61 (no
/// 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip44.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-61: info 10019, nutzap 9321 P2PK, cobro 7376', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final billetera = NostrKeys.generate(); // clave P2PK, no identidad
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    String proof({
      int amount = 1,
      String id = '000a93d6f8a1d2c4',
      String? lock,
      String nonce =
          'b00bdd0467b0090a25bdf2d2f0d45ac4e355c482c1418350f273a04fedaaee83',
      String c =
          '02277c66191736eb72fce9d975d08e3191f8f96afb73ab1eec37e4465683066d3f',
      bool dleq = false,
    }) =>
        jsonEncode({
          'amount': amount,
          'C': c,
          'id': id,
          'secret': jsonEncode([
            'P2PK',
            {'nonce': nonce, 'data': '02${lock ?? billetera.publicKey}'}
          ]),
          if (dleq) 'dleq': {'e': 'aa' * 32, 's': 'bb' * 32, 'r': 'cc' * 32},
        });

    cLector.enviar([
      'REQ',
      'nutzaps',
      {
        'kinds': [10019, 9321, 7376]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // Nota de Beto que Ana va a nutzapear.
    final nota =
        Event.create(beto, kind: 1, content: 'gran idea', createdAt: ahora);
    expect((await publicar(cBeto, nota))[2], isTrue);

    // Info 10019 de la spec: relays, mints con unidades, pubkey.
    final info = Event.create(beto,
        kind: 10019,
        content: '',
        tags: [
          ['relay', 'wss://relay1.example.com'],
          ['relay', 'wss://relay2.example.com'],
          ['mint', 'https://mint1.example.com', 'usd', 'sat'],
          ['mint', 'https://mint2.example.com', 'sat'],
          ['pubkey', billetera.publicKey],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, info))[2], isTrue);
    var vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect((vivo[2] as Map)['id'], info.id);

    // Nutzap de Ana: dos proofs (2 + 1 sat) lockeados a la
    // clave de billetera de Beto, uno con dleq.
    final nutzap = Event.create(ana,
        kind: 9321,
        content: 'Thanks for this great idea.',
        tags: [
          ['proof', proof(amount: 2)],
          [
            'proof',
            proof(amount: 1, nonce: '11' * 32, c: '03${'22' * 32}', dleq: true)
          ],
          ['unit', 'sat'],
          ['u', 'https://mint1.example.com'],
          ['e', nota.id, 'wss://relay1.example.com'],
          ['k', '1'],
          ['p', beto.publicKey],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cAna, nutzap))[2], isTrue);
    vivo = await cLector.siguiente();
    expect((vivo[2] as Map)['id'], nutzap.id);

    // Flujo de recepción de la spec: kinds + #p + #u.
    final recibidos = await pedir(cBeto, 'mis-nutzaps', {
      'kinds': [9321],
      '#p': [beto.publicKey],
      '#u': ['https://mint1.example.com'],
    });
    expect(recibidos.eventos.single['id'], nutzap.id);
    final deOtroMint = await pedir(cBeto, 'otro-mint', {
      'kinds': [9321],
      '#p': [beto.publicKey],
      '#u': ['https://mint2.example.com'],
    });
    expect(deOtroMint.eventos, isEmpty);

    // Nutzap a un artículo por coordenada a, en usd.
    final nutzapArticulo = Event.create(ana,
        kind: 9321,
        content: '',
        tags: [
          ['proof', proof(nonce: '33' * 32, c: '02${'44' * 32}')],
          ['unit', 'usd'],
          ['u', 'https://mint1.example.com'],
          ['a', '30023:${beto.publicKey}:mi-articulo'],
          ['k', '30023'],
          ['p', beto.publicKey],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cAna, nutzapArticulo))[2], isTrue);
    vivo = await cLector.siguiente();
    expect((vivo[2] as Map)['id'], nutzapArticulo.id);

    // Cobro: historial 7376 cifrado a Beto, e redeemed + p Ana.
    final cobro = Event.create(beto,
        kind: 7376,
        content: cifrarParaNip44(
            jsonEncode([
              ['direction', 'in'],
              ['amount', '3'],
              ['unit', 'sat'],
            ]),
            beto.privateKey,
            beto.publicKey),
        tags: [
          ['e', nutzap.id, 'wss://relay1.example.com', 'redeemed'],
          ['p', ana.publicKey],
        ],
        createdAt: ahora + 4);
    expect((await publicar(cBeto, cobro))[2], isTrue);
    vivo = await cLector.siguiente();
    expect((vivo[2] as Map)['id'], cobro.id);
    final porEmisora = await pedir(cAna, 'cobrados', {
      'kinds': [7376],
      '#p': [ana.publicKey],
    });
    expect(porEmisora.eventos.single['id'], cobro.id);

    // Reemplazo de la info (pubkey ya con 02) y vieja tardía.
    final info2 = Event.create(beto,
        kind: 10019,
        content: '',
        tags: [
          ['relay', 'wss://relay1.example.com'],
          ['mint', 'https://mint3.example.com', 'sat'],
          ['pubkey', '02${billetera.publicKey}'],
        ],
        createdAt: ahora + 10);
    expect((await publicar(cBeto, info2))[2], isTrue);
    vivo = await cLector.siguiente();
    expect((vivo[2] as Map)['id'], info2.id);
    final vieja = Event.create(beto,
        kind: 10019,
        content: '',
        tags: [
          ['relay', 'wss://relay1.example.com'],
          ['mint', 'https://mint1.example.com', 'sat'],
          ['pubkey', billetera.publicKey],
        ],
        createdAt: ahora + 5);
    final okVieja = await publicar(cBeto, vieja);
    expect(okVieja[2], isTrue);
    expect(okVieja[3], contains('duplicate'));
    final infoActual = await pedir(cAna, 'info-beto', {
      'kinds': [10019],
      'authors': [beto.publicKey],
    });
    expect(infoActual.eventos.single['id'], info2.id);
    cLector.enviar(['CLOSE', 'nutzaps']);

    // Rechazos: forma rota no entra ni se guarda.
    List<List<String>> infoOk() => [
          ['relay', 'wss://relay1.example.com'],
          ['mint', 'https://mint1.example.com', 'sat'],
          ['pubkey', billetera.publicKey],
        ];
    List<List<String>> nutzapOk() => [
          ['proof', proof()],
          ['u', 'https://mint1.example.com'],
          ['p', beto.publicKey],
        ];
    String proofCrudo(Map<String, dynamic> cambios) {
      final base = <String, dynamic>{
        'amount': 1,
        'C': '02${'55' * 32}',
        'id': '000a93d6f8a1d2c4',
        'secret': jsonEncode([
          'P2PK',
          {'nonce': '66' * 32, 'data': '02${billetera.publicKey}'}
        ]),
      };
      base.addAll(cambios);
      return jsonEncode(base);
    }

    final rechazos = <(NostrKeys, int, String, List<List<String>>, String)>[
      // Info 10019 rota.
      (beto, 10019, 'hola', infoOk(), 'NIP-61'),
      (beto, 10019, '', infoOk()..removeAt(0), 'NIP-61'),
      (
        beto,
        10019,
        '',
        [
          ['relay', 'https://relay1.example.com'],
          ...infoOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        beto,
        10019,
        '',
        [
          ['relay', 'wss://relay1.example.com'],
          ...infoOk()
        ],
        'NIP-61'
      ),
      (beto, 10019, '', infoOk()..removeAt(1), 'NIP-61'),
      (
        beto,
        10019,
        '',
        [
          infoOk()[0],
          ['mint', 'wss://mint1.example.com', 'sat'],
          infoOk()[2]
        ],
        'NIP-61'
      ),
      (
        beto,
        10019,
        '',
        [
          ...infoOk(),
          ['mint', 'https://mint1.example.com', 'usd']
        ],
        'NIP-61'
      ),
      (
        beto,
        10019,
        '',
        [
          infoOk()[0],
          ['mint', 'https://mint1.example.com', 'SAT'],
          infoOk()[2]
        ],
        'NIP-61'
      ),
      (beto, 10019, '', infoOk()..removeAt(2), 'NIP-61'),
      (
        beto,
        10019,
        '',
        [
          ...infoOk().sublist(0, 2),
          ['pubkey', beto.publicKey]
        ],
        'NIP-61'
      ),
      (
        beto,
        10019,
        '',
        [
          ...infoOk().sublist(0, 2),
          ['pubkey', '03${billetera.publicKey}']
        ],
        'NIP-61'
      ),
      (
        beto,
        10019,
        '',
        [
          ...infoOk(),
          ['pubkey', ana.publicKey]
        ],
        'NIP-61'
      ),
      // Nutzap 9321 roto: proofs.
      (ana, 9321, '', nutzapOk()..removeAt(0), 'NIP-61'),
      (
        ana,
        9321,
        '',
        [
          ['proof', 'no-json'],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofCrudo({'amount': 0})
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofCrudo({'id': 'xyz'})
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofCrudo({'C': 'no-hex'})
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofCrudo({'secret': 'secreto-plano'})
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofCrudo({
              'secret': jsonEncode([
                'P2PK',
                {'nonce': '66' * 32, 'data': billetera.publicKey}
              ])
            })
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofCrudo({
              'secret': jsonEncode([
                'P2PK',
                {'nonce': 'corto', 'data': '02${billetera.publicKey}'}
              ])
            })
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofCrudo({
              'dleq': {'e': 'aa' * 32, 's': 'bb' * 32}
            })
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          [
            'proof',
            proofCrudo({
              'witness': jsonEncode({
                'signatures': ['ab' * 32]
              })
            })
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ['proof', proof()],
          [
            'proof',
            proof(lock: ana.publicKey, nonce: '77' * 32, c: '02${'88' * 32}')
          ],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ['proof', proof()],
          ['proof', proof()],
          ...nutzapOk().sublist(1)
        ],
        'NIP-61'
      ),
      // Nutzap roto: tags de ruteo.
      (ana, 9321, '', nutzapOk()..removeAt(1), 'NIP-61'),
      (
        ana,
        9321,
        '',
        [
          nutzapOk()[0],
          ['u', 'wss://mint1.example.com'],
          nutzapOk()[2]
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ...nutzapOk(),
          ['u', 'https://mint2.example.com']
        ],
        'NIP-61'
      ),
      (ana, 9321, '', nutzapOk()..removeAt(2), 'NIP-61'),
      (
        ana,
        9321,
        '',
        [
          ...nutzapOk(),
          ['p', ana.publicKey]
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ...nutzapOk(),
          ['unit', 'SAT']
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ...nutzapOk(),
          ['e', 'no-hex']
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ...nutzapOk(),
          ['k', '1']
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ...nutzapOk(),
          ['a', '30023:${beto.publicKey}:mi-articulo'],
          ['k', '1']
        ],
        'NIP-61'
      ),
      (
        ana,
        9321,
        '',
        [
          ...nutzapOk(),
          ['a', '1:${beto.publicKey}:x']
        ],
        'NIP-61'
      ),
      // Cobro 7376: p sin redeemed / p no hex (NIP-60).
      (
        beto,
        7376,
        cifrarParaNip44('x', beto.privateKey, beto.publicKey),
        [
          ['p', ana.publicKey]
        ],
        'NIP-60'
      ),
      (
        beto,
        7376,
        cifrarParaNip44('x', beto.privateKey, beto.publicKey),
        [
          ['e', nutzap.id, '', 'redeemed'],
          ['p', 'no-hex']
        ],
        'NIP-60'
      ),
    ];
    for (var i = 0; i < rechazos.length; i++) {
      final (autor, kind, content, tags, nip) = rechazos[i];
      final e = Event.create(autor,
          kind: kind, content: content, tags: tags, createdAt: ahora + 30 + i);
      final c = autor == ana ? cAna : cBeto;
      final ok = await publicar(c, e);
      expect(ok[2], isFalse, reason: 'rechazo $i kind $kind: $ok');
      expect(ok[3], contains(nip), reason: 'rechazo $i: $ok');
    }
    // Nada de lo rechazado quedó guardado.
    final quedan = await pedir(cAna, 'quedan', {
      'kinds': [10019, 9321, 7376],
    });
    expect(quedan.eventos.map((e) => e['id']),
        containsAll([info2.id, nutzap.id, nutzapArticulo.id, cobro.id]));
    expect(quedan.eventos, hasLength(4));

    final info11 = await rt.info11();
    print('supported_nips: ${info11['supported_nips']}');
    expect(info11['supported_nips'], contains(61));
    expect(info11['supported_nips'], contains(65));
    expect(info11['supported_nips'], contains(66));
  });
}
