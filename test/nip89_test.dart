/// Test NIP-89 manejadores de app por WebSocket: la app
/// publica su ficha kind 31990 completa del ejemplo de la
/// spec (k 31337/30023, plantillas web nevent/nprofile/
/// genérica con `<bech32>`, ios/android, latest/next a
/// manifiestos 35128, metadata en content; llega en vivo),
/// otra app una ficha mínima con content vacío, Ana las
/// recomienda con kind 31989 (d=31337, tag a con hint y
/// plataforma, plataforma sola y hueco de hint) y publica
/// notas con tag client (completo y solo nombre). Se
/// consulta como manda la spec (REQ 31989 `#d`, 31990 `#k`),
/// la ficha se edita reemplazando por autor+d, la versión
/// vieja no pisa y la recomendación se retira publicando
/// una sin tags a. Rechazos sin guardar: d ausente/
/// duplicado/vacío/no-kind/cero a la izquierda/fuera de
/// rango, a que no apunta a 31990/roto/hint http/plataforma
/// rota/repetido, ficha sin k/k roto/repetido, web no-http/
/// sin host/entidad rota/repetido, ios sin esquema, latest/
/// next rotos o duplicados, content no-JSON/no-objeto/campo
/// con tipo roto, y tag client roto/duplicado en una nota;
/// NIP-11 declara 89 (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-89: ficha 31990, recomendación 31989, tag client', () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final app = NostrKeys.generate();
    final otra = NostrKeys.generate();
    final ana = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cApp = await rt.conectar();
    final cOtra = await rt.conectar();
    final cAna = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'fichas',
      {
        'kinds': [31990]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    final ficha = Event.create(app,
        kind: 31990,
        content: jsonEncode({
          'name': 'Zapstr',
          'about': 'Música en Nostr',
          'picture': 'https://zapstr.example.com/i.png',
          'website': 'https://zapstr.example.com',
        }),
        tags: [
          ['d', 'zapstr'],
          ['k', '31337'],
          ['k', '30023'],
          ['latest', '35128:${app.publicKey}:sitio', 'wss://relay.example.com'],
          ['next', '35128:${app.publicKey}:sitio-v2'],
          ['web', 'https://zapstr.example.com/a/<bech32>', 'naddr'],
          ['web', 'https://zapstr.example.com/p/<bech32>', 'nprofile'],
          ['web', 'https://zapstr.example.com/e/<bech32>'],
          ['ios', 'zapstr://e/<bech32>'],
          ['android', 'https://zapstr.example.com/e/<bech32>'],
        ],
        createdAt: ahora);
    expect((await publicar(cApp, ficha))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], ficha.id);
    print('en vivo ficha 31990 Zapstr (k 31337/30023)');
    cLector.enviar(['CLOSE', 'fichas']);

    // Ficha mínima: content vacío = usar el kind 0 del autor.
    final minima = Event.create(otra,
        kind: 31990,
        content: '',
        tags: [
          ['d', 'otra-app'],
          ['k', '31337'],
          ['web', 'https://otra.example.com/<bech32>'],
        ],
        createdAt: ahora + 10);
    expect((await publicar(cOtra, minima))[2], isTrue);

    // Ana recomienda ambas para kind 31337.
    final coordApp = '31990:${app.publicKey}:zapstr';
    final coordOtra = '31990:${otra.publicKey}:otra-app';
    final recomendacion = Event.create(ana,
        kind: 31989,
        content: '',
        tags: [
          ['d', '31337'],
          ['a', coordApp, 'wss://relay.example.com', 'web'],
          ['a', coordApp, 'ios'],
          ['a', coordOtra, '', 'android'],
        ],
        createdAt: ahora + 20);
    expect((await publicar(cAna, recomendacion))[2], isTrue);

    // Notas con tag client: completo y solo nombre.
    final nota = Event.create(ana,
        kind: 1,
        content: 'escuchando un tema',
        tags: [
          ['client', 'Zapstr', coordApp, 'wss://relay.example.com']
        ],
        createdAt: ahora + 30);
    expect((await publicar(cAna, nota))[2], isTrue);
    final notaSimple = Event.create(ana,
        kind: 1,
        content: 'desde otra app',
        tags: [
          ['client', 'OtraApp']
        ],
        createdAt: ahora + 31);
    expect((await publicar(cAna, notaSimple))[2], isTrue);

    // Consultas del flujo de la spec.
    var r = await pedir(cLector, 'q1', {
      'kinds': [31989],
      '#d': ['31337']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {recomendacion.id});
    r = await pedir(cLector, 'q2', {
      'kinds': [31990],
      '#k': ['31337']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {ficha.id, minima.id});
    r = await pedir(cLector, 'q3', {
      'kinds': [31990],
      '#k': ['30023']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {ficha.id});
    print('REQ 31989 #d y 31990 #k de la spec: OK');

    // Edición de la ficha: mismo autor+d reemplaza.
    final fichaV2 = Event.create(app,
        kind: 31990,
        content: jsonEncode({'name': 'Zapstr 2'}),
        tags: [
          ['d', 'zapstr'],
          ['k', '31337'],
          ['web', 'https://zapstr.example.com/e/<bech32>'],
        ],
        createdAt: ahora + 40);
    expect((await publicar(cApp, fichaV2))[2], isTrue);

    // Versión vieja tardía del mismo d: no pisa a la vigente.
    final vieja = Event.create(app,
        kind: 31990,
        content: jsonEncode({'name': 'Zapstr vieja'}),
        tags: [
          ['d', 'zapstr'],
          ['k', '31337'],
          ['web', 'https://vieja.example.com/<bech32>'],
        ],
        createdAt: ahora + 35);
    final okVieja = await publicar(cApp, vieja);
    print('versión vieja de la ficha: $okVieja');
    expect(okVieja[3], contains('duplicate'));

    r = await pedir(cLector, 'q4', {
      'kinds': [31990],
      '#k': ['31337']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {fichaV2.id, minima.id});

    // Retirar la recomendación: una más nueva sin tags a.
    final retirada = Event.create(ana,
        kind: 31989,
        content: '',
        tags: [
          ['d', '31337']
        ],
        createdAt: ahora + 50);
    expect((await publicar(cAna, retirada))[2], isTrue);
    r = await pedir(cLector, 'q5', {
      'kinds': [31989],
      '#d': ['31337']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {retirada.id});
    print('ficha reemplazada y recomendación retirada: OK');

    // Rechazos: forma inválida no se guarda.
    final invalidos = <(String, int, String, List<List<String>>)>[
      (
        '31989 sin d',
        31989,
        '',
        [
          ['a', coordApp]
        ]
      ),
      (
        '31989 d duplicado',
        31989,
        '',
        [
          ['d', '31337'],
          ['d', '31337'],
          ['a', coordApp]
        ]
      ),
      (
        '31989 d no-kind',
        31989,
        '',
        [
          ['d', 'musica'],
          ['a', coordApp]
        ]
      ),
      (
        '31989 d cero a la izquierda',
        31989,
        '',
        [
          ['d', '031337'],
          ['a', coordApp]
        ]
      ),
      (
        '31989 d fuera de rango',
        31989,
        '',
        [
          ['d', '65536'],
          ['a', coordApp]
        ]
      ),
      (
        '31989 a no apunta a 31990',
        31989,
        '',
        [
          ['d', '31337'],
          ['a', '30023:${app.publicKey}:zapstr']
        ]
      ),
      (
        '31989 a roto',
        31989,
        '',
        [
          ['d', '31337'],
          ['a', 'sin-coordenada']
        ]
      ),
      (
        '31989 a con d vacío',
        31989,
        '',
        [
          ['d', '31337'],
          ['a', '31990:${app.publicKey}:']
        ]
      ),
      (
        '31989 a hint http',
        31989,
        '',
        [
          ['d', '31337'],
          ['a', coordApp, 'https://relay.example.com', 'web']
        ]
      ),
      (
        '31989 a plataforma rota',
        31989,
        '',
        [
          ['d', '31337'],
          ['a', coordApp, 'wss://relay.example.com', 'Web OS']
        ]
      ),
      (
        '31989 a repetido misma plataforma',
        31989,
        '',
        [
          ['d', '31337'],
          ['a', coordApp, 'web'],
          ['a', coordApp, 'web']
        ]
      ),
      (
        '31990 sin d',
        31990,
        '',
        [
          ['k', '31337']
        ]
      ),
      (
        '31990 d vacío',
        31990,
        '',
        [
          ['d', ''],
          ['k', '31337']
        ]
      ),
      (
        '31990 sin k',
        31990,
        '',
        [
          ['d', 'sin-k']
        ]
      ),
      (
        '31990 k roto',
        31990,
        '',
        [
          ['d', 'roto-k'],
          ['k', 'kind-1']
        ]
      ),
      (
        '31990 k cero a la izquierda',
        31990,
        '',
        [
          ['d', 'roto-k2'],
          ['k', '031337']
        ]
      ),
      (
        '31990 k fuera de rango',
        31990,
        '',
        [
          ['d', 'roto-k3'],
          ['k', '65536']
        ]
      ),
      (
        '31990 k repetido',
        31990,
        '',
        [
          ['d', 'roto-k4'],
          ['k', '31337'],
          ['k', '31337']
        ]
      ),
      (
        '31990 web no-http',
        31990,
        '',
        [
          ['d', 'roto-web'],
          ['k', '1'],
          ['web', 'ftp://example.com/<bech32>']
        ]
      ),
      (
        '31990 web sin host',
        31990,
        '',
        [
          ['d', 'roto-web2'],
          ['k', '1'],
          ['web', 'https:///e/<bech32>']
        ]
      ),
      (
        '31990 web entidad rota',
        31990,
        '',
        [
          ['d', 'roto-web3'],
          ['k', '1'],
          ['web', 'https://example.com/<bech32>', 'NEvent']
        ]
      ),
      (
        '31990 web repetido misma entidad',
        31990,
        '',
        [
          ['d', 'roto-web4'],
          ['k', '1'],
          ['web', 'https://a.example.com/<bech32>', 'nevent'],
          ['web', 'https://b.example.com/<bech32>', 'nevent']
        ]
      ),
      (
        '31990 ios sin esquema',
        31990,
        '',
        [
          ['d', 'roto-ios'],
          ['k', '1'],
          ['ios', 'zapstr/e/<bech32>']
        ]
      ),
      (
        '31990 latest no es 35128',
        31990,
        '',
        [
          ['d', 'roto-latest'],
          ['k', '1'],
          ['latest', '31990:${app.publicKey}:sitio']
        ]
      ),
      (
        '31990 latest hint http',
        31990,
        '',
        [
          ['d', 'roto-latest2'],
          ['k', '1'],
          [
            'latest',
            '35128:${app.publicKey}:sitio',
            'https://relay.example.com'
          ]
        ]
      ),
      (
        '31990 next duplicado',
        31990,
        '',
        [
          ['d', 'roto-next'],
          ['k', '1'],
          ['next', '35128:${app.publicKey}:v2'],
          ['next', '35128:${app.publicKey}:v3']
        ]
      ),
      (
        '31990 content no-JSON',
        31990,
        'Zapstr',
        [
          ['d', 'roto-content'],
          ['k', '1']
        ]
      ),
      (
        '31990 content no-objeto',
        31990,
        '["Zapstr"]',
        [
          ['d', 'roto-content2'],
          ['k', '1']
        ]
      ),
      (
        '31990 content name número',
        31990,
        jsonEncode({'name': 42}),
        [
          ['d', 'roto-content3'],
          ['k', '1']
        ]
      ),
      (
        '31990 content picture ftp',
        31990,
        jsonEncode({'picture': 'ftp://example.com/i.png'}),
        [
          ['d', 'roto-content4'],
          ['k', '1']
        ]
      ),
      (
        'client nombre vacío',
        1,
        'nota',
        [
          ['client', '  ']
        ]
      ),
      (
        'client duplicado',
        1,
        'nota',
        [
          ['client', 'Zapstr'],
          ['client', 'OtraApp']
        ]
      ),
      (
        'client dirección no 31990',
        1,
        'nota',
        [
          ['client', 'Zapstr', '30023:${app.publicKey}:zapstr']
        ]
      ),
      (
        'client hint http',
        1,
        'nota',
        [
          ['client', 'Zapstr', coordApp, 'https://relay.example.com']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, kind, content, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: kind, content: content, tags: tags, createdAt: ahora + 100 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-89'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q6', {
      'kinds': [31990]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {fichaV2.id, minima.id});
    r = await pedir(cLector, 'q7', {
      'kinds': [31989]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {retirada.id});
    r = await pedir(cLector, 'q8', {
      'kinds': [1]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {nota.id, notaSimple.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(89));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
