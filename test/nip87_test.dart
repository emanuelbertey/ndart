/// Test NIP-87 descubrimiento de mints ecash por WebSocket:
/// un mint Cashu publica su anuncio 38172 (d = pubkey del mint,
/// u https, nuts, n mainnet, metadata JSON) y una federación
/// su 38173 (d = id de federación, dos invitaciones fed11,
/// modules, n signet, content vacío, alt desconocido que
/// pasa); Ana recomienda el Cashu y Beto el Fedimint con
/// 38000 (k + d + u con marca + a a la coordenada con hint y
/// marca, reseña en content). Llega en vivo y se consulta por
/// `#k`, `#d` y `#u` (el flujo de la spec: recomendaciones de
/// tu red y de ahí al anuncio). Anuncio y recomendación se
/// reemplazan por autor+kind+d. Rechazos sin guardar ni pisar
/// lo válido: sin d / d duplicado / d con espacios, anuncio
/// sin u, u de la otra forma (fed11 en Cashu, https en
/// Fedimint), marca cruzada, u repetido, nuts con espacios /
/// repetido / cero, modules en Cashu, nuts en Fedimint, red
/// desconocida o duplicada, content que no es objeto JSON,
/// recomendación sin k / k de otro kind / k duplicado, a de
/// otro kind / otro d / pubkey no hex / hint http / marca
/// cruzada. NIP-11 declara 87 (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-87: anuncios 38172/38173, recomendaciones 38000 y filtros',
      () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final mintCashu = NostrKeys.generate();
    final federacion = NostrKeys.generate();
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cMint = await rt.conectar();
    final cFed = await rt.conectar();
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    const dCashu =
        '02abababababababababababababababababababababababababababababababab';
    const dFed =
        'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd';
    const urlCashu = 'https://cashu.example.com';

    cLector.enviar([
      'REQ',
      'mints',
      {
        'kinds': [38000, 38172, 38173]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // Anuncio Cashu de la spec, con metadata en content.
    final anuncioCashu = Event.create(mintCashu,
        kind: 38172,
        content: jsonEncode({'name': 'Mint de ejemplo'}),
        tags: [
          ['d', dCashu],
          ['u', urlCashu],
          ['nuts', '1,2,3,4,5,6,7'],
          ['n', 'mainnet'],
        ],
        createdAt: ahora);
    expect((await publicar(cMint, anuncioCashu))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], anuncioCashu.id);
    print('en vivo anuncio Cashu 38172: OK');
    cLector.enviar(['CLOSE', 'mints']);

    // Anuncio Fedimint: dos invitaciones, content vacío.
    final anuncioFed = Event.create(federacion,
        kind: 38173,
        content: '',
        tags: [
          ['d', dFed],
          ['u', 'fed11abc123'],
          ['u', 'fed11xyz789'],
          ['modules', 'lightning,wallet,mint'],
          ['n', 'signet'],
          ['alt', 'Federación de ejemplo'],
        ],
        createdAt: ahora + 10);
    expect((await publicar(cFed, anuncioFed))[2], isTrue);

    // Recomendaciones con u/a marcados como en la spec.
    final recAna = Event.create(ana,
        kind: 38000,
        content: 'Confío en este mint',
        tags: [
          ['k', '38172'],
          ['d', dCashu],
          ['u', urlCashu, 'cashu'],
          [
            'a',
            '38172:${mintCashu.publicKey}:$dCashu',
            'wss://relay.example.com',
            'cashu'
          ],
        ],
        createdAt: ahora + 20);
    expect((await publicar(cAna, recAna))[2], isTrue);
    final recBeto = Event.create(beto,
        kind: 38000,
        content: '',
        tags: [
          ['k', '38173'],
          ['d', dFed],
          ['u', 'fed11abc123', 'fedimint'],
          ['a', '38173:${federacion.publicKey}:$dFed'],
        ],
        createdAt: ahora + 30);
    expect((await publicar(cBeto, recBeto))[2], isTrue);

    // Flujo de la spec: recomendaciones por #k, anuncio por #d.
    var r = await pedir(cLector, 'q1', {
      'kinds': [38000],
      '#k': ['38173']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {recBeto.id});
    r = await pedir(cLector, 'q2', {
      '#d': [dCashu]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {anuncioCashu.id, recAna.id});
    r = await pedir(cLector, 'q3', {
      '#u': [urlCashu]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {anuncioCashu.id, recAna.id});
    print('filtros #k, #d y #u: OK');

    // Reemplazo direccionable: anuncio y recomendación nuevos
    // pisan a los anteriores con el mismo d.
    final anuncioCashu2 = Event.create(mintCashu,
        kind: 38172,
        content: '',
        tags: [
          ['d', dCashu],
          ['u', urlCashu],
          ['nuts', '1,2,3,4,5,6,7,8,9,10,11,12'],
          ['n', 'mainnet'],
        ],
        createdAt: ahora + 40);
    expect((await publicar(cMint, anuncioCashu2))[2], isTrue);
    final recAna2 = Event.create(ana,
        kind: 38000,
        content: 'Sigue andando bien',
        tags: [
          ['k', '38172'],
          ['d', dCashu],
          ['a', '38172:${mintCashu.publicKey}:$dCashu'],
        ],
        createdAt: ahora + 50);
    expect((await publicar(cAna, recAna2))[2], isTrue);
    r = await pedir(cLector, 'q4', {
      '#d': [dCashu]
    });
    expect(
        r.eventos.map((e) => e['id']).toSet(), {anuncioCashu2.id, recAna2.id});
    print('reemplazo por autor+kind+d: OK');

    // Rechazos: forma inválida no se guarda ni pisa lo válido.
    final invalidos = <(String, NostrKeys, int, String, List<List<String>>)>[
      (
        'anuncio sin d',
        mintCashu,
        38172,
        '',
        [
          ['u', urlCashu]
        ]
      ),
      (
        'd duplicado',
        mintCashu,
        38172,
        '',
        [
          ['d', dCashu],
          ['d', dCashu],
          ['u', urlCashu]
        ]
      ),
      (
        'd con espacios',
        mintCashu,
        38172,
        '',
        [
          ['d', 'mint de ejemplo'],
          ['u', urlCashu]
        ]
      ),
      (
        'anuncio sin u',
        mintCashu,
        38172,
        '',
        [
          ['d', dCashu],
          ['nuts', '1,2']
        ]
      ),
      (
        'u Cashu no es URL',
        mintCashu,
        38172,
        '',
        [
          ['d', dCashu],
          ['u', 'cashu.example.com']
        ]
      ),
      (
        'u Cashu es fed11',
        mintCashu,
        38172,
        '',
        [
          ['d', dCashu],
          ['u', 'fed11abc123']
        ]
      ),
      (
        'u Fedimint es https',
        federacion,
        38173,
        '',
        [
          ['d', dFed],
          ['u', 'https://fed.example.com']
        ]
      ),
      (
        'marca cruzada en anuncio',
        mintCashu,
        38172,
        '',
        [
          ['d', dCashu],
          ['u', urlCashu, 'fedimint']
        ]
      ),
      (
        'u repetido',
        federacion,
        38173,
        '',
        [
          ['d', dFed],
          ['u', 'fed11abc123'],
          ['u', 'fed11abc123']
        ]
      ),
      (
        'nuts con espacios',
        mintCashu,
        38172,
        '',
        [
          ['d', dCashu],
          ['u', urlCashu],
          ['nuts', '1, 2, 3']
        ]
      ),
      (
        'nuts repetido',
        mintCashu,
        38172,
        '',
        [
          ['d', dCashu],
          ['u', urlCashu],
          ['nuts', '1,2,2']
        ]
      ),
      (
        'nuts cero',
        mintCashu,
        38172,
        '',
        [
          ['d', dCashu],
          ['u', urlCashu],
          ['nuts', '0,1']
        ]
      ),
      (
        'modules en Cashu',
        mintCashu,
        38172,
        '',
        [
          ['d', dCashu],
          ['u', urlCashu],
          ['modules', 'mint']
        ]
      ),
      (
        'nuts en Fedimint',
        federacion,
        38173,
        '',
        [
          ['d', dFed],
          ['u', 'fed11abc123'],
          ['nuts', '1,2']
        ]
      ),
      (
        'red desconocida',
        mintCashu,
        38172,
        '',
        [
          ['d', dCashu],
          ['u', urlCashu],
          ['n', 'bitcoin']
        ]
      ),
      (
        'red duplicada',
        mintCashu,
        38172,
        '',
        [
          ['d', dCashu],
          ['u', urlCashu],
          ['n', 'mainnet'],
          ['n', 'testnet']
        ]
      ),
      (
        'content no JSON',
        mintCashu,
        38172,
        'Mint de ejemplo',
        [
          ['d', dCashu],
          ['u', urlCashu]
        ]
      ),
      (
        'content JSON lista',
        mintCashu,
        38172,
        '["Mint"]',
        [
          ['d', dCashu],
          ['u', urlCashu]
        ]
      ),
      (
        'recomendación sin k',
        ana,
        38000,
        '',
        [
          ['d', dCashu],
          ['u', urlCashu]
        ]
      ),
      (
        'k de otro kind',
        ana,
        38000,
        '',
        [
          ['k', '1'],
          ['d', dCashu]
        ]
      ),
      (
        'k duplicado',
        ana,
        38000,
        '',
        [
          ['k', '38172'],
          ['k', '38173'],
          ['d', dCashu]
        ]
      ),
      (
        'a de otro kind',
        ana,
        38000,
        '',
        [
          ['k', '38172'],
          ['d', dCashu],
          ['a', '38173:${mintCashu.publicKey}:$dCashu']
        ]
      ),
      (
        'a de otro d',
        ana,
        38000,
        '',
        [
          ['k', '38172'],
          ['d', dCashu],
          ['a', '38172:${mintCashu.publicKey}:otro-mint']
        ]
      ),
      (
        'a pubkey no hex',
        ana,
        38000,
        '',
        [
          ['k', '38172'],
          ['d', dCashu],
          ['a', '38172:no-es-pubkey:$dCashu']
        ]
      ),
      (
        'a hint http',
        ana,
        38000,
        '',
        [
          ['k', '38172'],
          ['d', dCashu],
          [
            'a',
            '38172:${mintCashu.publicKey}:$dCashu',
            'https://relay.example.com'
          ]
        ]
      ),
      (
        'a marca cruzada',
        ana,
        38000,
        '',
        [
          ['k', '38172'],
          ['d', dCashu],
          [
            'a',
            '38172:${mintCashu.publicKey}:$dCashu',
            'wss://relay.example.com',
            'fedimint'
          ]
        ]
      ),
      (
        'u marca cruzada en recomendación',
        ana,
        38000,
        '',
        [
          ['k', '38172'],
          ['d', dCashu],
          ['u', urlCashu, 'fedimint']
        ]
      ),
      (
        'u forma cruzada en recomendación',
        beto,
        38000,
        '',
        [
          ['k', '38173'],
          ['d', dFed],
          ['u', 'https://fed.example.com']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, claves, kind, content, tags) = invalidos[i];
      final ev = Event.create(claves,
          kind: kind, content: content, tags: tags, createdAt: ahora + 100 + i);
      final cliente = claves == mintCashu
          ? cMint
          : claves == federacion
              ? cFed
              : claves == ana
                  ? cAna
                  : cBeto;
      final ok = await publicar(cliente, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-87'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }
    r = await pedir(cLector, 'q5', {
      'kinds': [38000, 38172, 38173]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {anuncioCashu2.id, anuncioFed.id, recAna2.id, recBeto.id});
    print('los inválidos no se guardaron ni pisaron lo válido: OK');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(87));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
