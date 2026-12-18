/// Test NIP-99 clasificados por WebSocket: Ana publica un
/// kind 30402 completo del ejemplo de la spec (d, title,
/// summary, published_at, t, image con dimensión, location,
/// price USD, status active, g, referencias e/a; llega en
/// vivo), lo edita a sold con el mismo `d` y reemplaza, una
/// versión vieja no pisa, Beto publica uno mínimo con price
/// recurrente en btc y un borrador 30403 incompleto; se
/// consulta por `#d`/`#t`/`#g`. Rechazos sin guardar: sin
/// descripción/title/d, d duplicado/vacío, title/summary/
/// location duplicados o vacíos, published_at roto/futuro/
/// duplicado, price duplicado/corto/monto no numérico/
/// moneda rota/frecuencia con espacios, status roto/
/// duplicado, image rota/dimensión rota/repetida, g roto/
/// repetido, e/a rotos o repetidos; NIP-11 declara 99
/// (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-99: clasificado completo, sold reemplaza, filtros', () async {
    final rt = await levantar();
    addTearDown(rt.close);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'avisos',
      {
        'kinds': [30402]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    List<List<String>> tagsAna(String status) => [
          ['d', 'bici-rodado-29'],
          ['title', 'Bicicleta rodado 29'],
          ['summary', 'Poco uso, service al día'],
          ['published_at', '${ahora - 3600}'],
          ['t', 'bicicletas'],
          ['image', 'https://example.com/bici.jpg', '256x256'],
          ['image', 'https://example.com/bici-2.jpg'],
          ['location', 'Montevideo'],
          ['price', '100', 'USD'],
          ['status', status],
          ['g', '6gydj'],
          ['e', 'b' * 64, 'wss://relay.example.com'],
          [
            'a',
            '30023:${beto.publicKey}:guia-bicis',
            'wss://relay.example.com'
          ],
        ];

    final completo = Event.create(ana,
        kind: 30402,
        content: 'Vendo **bicicleta** rodado 29, poco uso.',
        tags: tagsAna('active'),
        createdAt: ahora);
    expect((await publicar(cAna, completo))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], completo.id);
    print('en vivo clasificado 30402: ${vivo[2]['content']}');
    cLector.enviar(['CLOSE', 'avisos']);

    // Edición a sold con el mismo d: reemplaza en SQLite.
    final vendido = Event.create(ana,
        kind: 30402,
        content: 'Vendo **bicicleta** rodado 29. VENDIDA.',
        tags: tagsAna('sold'),
        createdAt: ahora + 10);
    expect((await publicar(cAna, vendido))[2], isTrue);

    // Versión vieja (created_at menor) no pisa la sold.
    final vieja = Event.create(ana,
        kind: 30402,
        content: 'Versión vieja que no debe pisar.',
        tags: tagsAna('active'),
        createdAt: ahora + 5);
    await publicar(cAna, vieja);

    // Beto: mínimo con precio recurrente en btc (moneda
    // ISO-like minúscula de la spec) y borrador incompleto.
    final alquiler = Event.create(beto,
        kind: 30402,
        content: 'Alquilo cuarto cerca de la rambla.',
        tags: [
          ['d', 'cuarto-rambla'],
          ['title', 'Cuarto en alquiler'],
          ['price', '0.005', 'btc', 'month'],
          ['t', 'alquileres'],
        ],
        createdAt: ahora + 20);
    expect((await publicar(cBeto, alquiler))[2], isTrue);
    final borrador = Event.create(beto,
        kind: 30403,
        content: '',
        tags: [
          ['d', 'aviso-en-preparacion'],
        ],
        createdAt: ahora + 21);
    expect((await publicar(cBeto, borrador))[2], isTrue);

    var r = await pedir(cLector, 'q1', {
      'kinds': [30402],
      '#d': ['bici-rodado-29']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {vendido.id});
    r = await pedir(cLector, 'q2', {
      'kinds': [30402],
      '#t': ['bicicletas']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {vendido.id});
    r = await pedir(cLector, 'q3', {
      'kinds': [30402],
      '#g': ['6gydj']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {vendido.id});
    r = await pedir(cLector, 'q4', {
      'kinds': [30403]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {borrador.id});
    print('filtros #d/#t/#g y borrador 30403: OK');

    // Rechazos: forma inválida no se guarda.
    List<List<String>> base() => [
          ['d', 'aviso-roto'],
          ['title', 'Aviso'],
          ['price', '50', 'USD'],
        ];
    List<List<String>> sin(String nombre) => [
          for (final t in base())
            if (t[0] != nombre) t
        ];
    List<List<String>> con(List<String> tag) => [...base(), tag];
    List<List<String>> reemplazando(String nombre, List<String> tag) => [
          for (final t in base())
            if (t[0] == nombre) tag else t
        ];

    final invalidos = <(String, String, List<List<String>>)>[
      ('sin descripción', '', base()),
      ('sin title', 'texto', sin('title')),
      ('sin d', 'texto', sin('d')),
      ('d duplicado', 'texto', con(['d', 'otro'])),
      ('d vacío', 'texto', reemplazando('d', ['d', ''])),
      ('title duplicado', 'texto', con(['title', 'Otro'])),
      ('title vacío', 'texto', reemplazando('title', ['title', '  '])),
      (
        'summary duplicado',
        'texto',
        [
          ...con(['summary', 'a']),
          ['summary', 'b']
        ]
      ),
      ('location vacía', 'texto', con(['location', '  '])),
      ('published_at roto', 'texto', con(['published_at', 'ayer'])),
      (
        'published_at futuro',
        'texto',
        con(['published_at', '${ahora + 99999}'])
      ),
      (
        'published_at duplicado',
        'texto',
        [
          ...con(['published_at', '$ahora']),
          ['published_at', '$ahora']
        ]
      ),
      ('price duplicado', 'texto', con(['price', '60', 'USD'])),
      ('price sin moneda', 'texto', reemplazando('price', ['price', '50'])),
      (
        'price monto no numérico',
        'texto',
        reemplazando('price', ['price', 'cincuenta', 'USD'])
      ),
      (
        'price monto negativo',
        'texto',
        reemplazando('price', ['price', '-50', 'USD'])
      ),
      (
        'price moneda rota',
        'texto',
        reemplazando('price', ['price', '50', 'US'])
      ),
      (
        'price frecuencia con espacios',
        'texto',
        reemplazando('price', ['price', '50', 'USD', 'por mes'])
      ),
      ('status roto', 'texto', con(['status', 'pending'])),
      (
        'status duplicado',
        'texto',
        [
          ...con(['status', 'active']),
          ['status', 'sold']
        ]
      ),
      ('image rota', 'texto', con(['image', 'ftp://example.com/x.jpg'])),
      (
        'image dimensión rota',
        'texto',
        con(['image', 'https://example.com/x.jpg', 'grande'])
      ),
      (
        'image repetida',
        'texto',
        [
          ...con(['image', 'https://example.com/x.jpg']),
          ['image', 'https://example.com/x.jpg']
        ]
      ),
      ('g roto', 'texto', con(['g', '6GYDJ!'])),
      (
        'g repetido',
        'texto',
        [
          ...con(['g', '6gydj']),
          ['g', '6gydj']
        ]
      ),
      ('e roto', 'texto', con(['e', 'xyz'])),
      (
        'e hint roto',
        'texto',
        con(['e', 'b' * 64, 'https://relay.example.com'])
      ),
      ('a roto', 'texto', con(['a', 'sin-coordenada'])),
      (
        'a repetido',
        'texto',
        [
          ...con(['a', '30023:${beto.publicKey}:guia']),
          ['a', '30023:${beto.publicKey}:guia']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, content, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: 30402,
          content: content,
          tags: tags,
          createdAt: ahora + 100 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-99'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q5', {
      'kinds': [30402]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {vendido.id, alquiler.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(99));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
