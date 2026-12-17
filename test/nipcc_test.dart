/// Test NIP-CC por WebSocket: el dueño publica el tesoro
/// 37516 del ejemplo de la spec (geohashes `g` en prefijos
/// de 3 a 8, `D`/`T`/`S`, tipo, hint, image y relay
/// preferido `r` ws(s)), lo edita y reemplaza por `d`; una
/// buscadora deja log encontrado 7516 verificado con el
/// 7517 embebido firmado por la clave de verificación
/// (finder = autora, `naddr` = el tesoro), la prueba 7517
/// suelta también entra, otro deja log `dnf` 1111 NIP-22
/// sobre el tesoro y el dueño lo retira con `archived`;
/// la colección 37517 agrupa dos tesoros y se sirve por
/// `#a`/`#g`. Rechazos sin guardar ni pisar la ficha
/// válida: sin `d`/`name`/`g`/`D`/`T`/`S`, `D` fuera de
/// 1-5, `S` desconocido, geohash roto/repetido/no-prefijo,
/// dos `mission`, `r` no ws(s), `verification` no hex,
/// `first-to-find` sin verification, `F` sin
/// first-to-find, 7516 sin `a`/a otro kind/con prueba de
/// otro finder/otro tesoro/firma tocada, 7517 con content
/// que no nombra al finder o `a` sin naddr, 1111 con `t`
/// de log desconocido o `archived` ajeno y 37517 sin `a`/
/// con tesoro repetido/`theme` desconocido. NIP-11 declara
/// CC en extensiones (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/nip19.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test(
      'NIP-CC: tesoro 37516, logs 7516/1111, prueba 7517, '
      'colección 37517', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final duenio = NostrKeys.generate();
    final buscadora = NostrKeys.generate();
    final otro = NostrKeys.generate();
    final claveVerificacion = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cDuenio = await rt.conectar();
    final cBuscadora = await rt.conectar();
    final cOtro = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [37516, 7516]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    List<List<String>> tagsTesoro(String nombre) => [
          ['d', 'first-treasure-1748619568668'],
          ['name', nombre],
          ['g', 'u4x'],
          ['g', 'u4xs'],
          ['g', 'u4xsu'],
          ['g', 'u4xsu6'],
          ['g', 'u4xsu6r'],
          ['g', 'u4xsu6ry'],
          ['g', 'u4xsu6ryb'],
          ['D', '1'],
          ['T', '1'],
          ['S', 'small'],
          ['t', 'traditional'],
          ['hint', 'In the branches'],
          ['image', 'https://blossom.primal.net/ejemplo.jpg'],
          ['r', 'wss://relay.example'],
          ['verification', claveVerificacion.publicKey],
        ];
    final tesoro = Event.create(duenio,
        kind: 37516,
        content: 'The first Nostr treasure!',
        tags: tagsTesoro('First Treasure'),
        createdAt: ahora);
    expect((await publicar(cDuenio, tesoro))[2], isTrue);
    var m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], tesoro.id);

    // Edición: mismo autor+kind+d reemplaza; la vieja no pisa.
    final tesoro2 = Event.create(duenio,
        kind: 37516,
        content: 'The first Nostr treasure!',
        tags: tagsTesoro('First Treasure (v2)'),
        createdAt: ahora + 10);
    expect((await publicar(cDuenio, tesoro2))[2], isTrue);
    expect((await cLector.siguiente())[2]['id'], tesoro2.id);
    final tesoroViejo = Event.create(duenio,
        kind: 37516,
        content: 'viejo',
        tags: tagsTesoro('Viejo'),
        createdAt: ahora + 5);
    expect((await publicar(cDuenio, tesoroViejo))[2], isTrue);

    // Segundo tesoro first-to-find + art con mission, para
    // la colección y para que F/modificadores válidos entren.
    final tesoroFtf = Event.create(duenio,
        kind: 37516,
        content: 'Linocut, edition of 1.',
        tags: [
          ['d', 'linocut-1'],
          ['name', 'Linocut Aftermath'],
          ['g', 'u4xsu6ry'],
          ['D', '2'],
          ['T', '2'],
          ['S', 'small'],
          ['t', 'traditional'],
          ['n', 'first-to-find'],
          ['n', 'art'],
          ['n', 'modificador-futuro'],
          ['mission', 'Bring a token of nature'],
          ['verification', claveVerificacion.publicKey],
        ],
        createdAt: ahora + 11);
    expect((await publicar(cDuenio, tesoroFtf))[2], isTrue);
    expect((await cLector.siguiente())[2]['id'], tesoroFtf.id);

    // Prueba 7517: la firma la clave escondida en el lugar,
    // nombra a la buscadora y apunta al tesoro por naddr.
    final coord = '37516:${duenio.publicKey}:first-treasure-1748619568668';
    final naddr =
        encodeNaddr('first-treasure-1748619568668', duenio.publicKey, 37516);
    Event prueba(NostrKeys finder, String destino, int t) => Event.create(
        claveVerificacion,
        kind: 7517,
        content: 'Geocache verification for ${encodeNpub(finder.publicKey)}',
        tags: [
          ['a', '${finder.publicKey}:$destino']
        ],
        createdAt: t);
    final pruebaBuscadora = prueba(buscadora, naddr, ahora + 12);
    // Suelta también entra (redundancia de la spec).
    expect((await publicar(cBuscadora, pruebaBuscadora))[2], isTrue);

    // Log encontrado verificado: prueba embebida coherente.
    final log = Event.create(buscadora,
        kind: 7516,
        content: 'Found it! Great hiding spot.',
        tags: [
          ['a', coord],
          ['image', 'https://example.com/foto.jpg'],
          ['verification', jsonEncode(pruebaBuscadora.toJson())],
        ],
        createdAt: ahora + 13);
    expect((await publicar(cBuscadora, log))[2], isTrue);
    m = await cLector.siguiente();
    expect(m[2]['id'], log.id);
    cLector.enviar(['CLOSE', 'vivo']);

    // Log dnf 1111 NIP-22 sobre el tesoro y retiro del dueño.
    List<List<String>> tagsLog(String tipo) => [
          ['A', coord],
          ['K', '37516'],
          ['P', duenio.publicKey],
          ['a', coord],
          ['k', '37516'],
          ['p', duenio.publicKey],
          ['t', tipo],
        ];
    final dnf = Event.create(otro,
        kind: 1111,
        content: 'Searched for 30 minutes but couldnt find it.',
        tags: tagsLog('dnf'),
        createdAt: ahora + 14);
    expect((await publicar(cOtro, dnf))[2], isTrue);
    final retiro = Event.create(duenio,
        kind: 1111,
        content: 'Retirado, gracias por buscar.',
        tags: tagsLog('archived'),
        createdAt: ahora + 15);
    expect((await publicar(cDuenio, retiro))[2], isTrue);

    // Colección 37517 con los dos tesoros, orden preservado.
    final coordFtf = '37516:${duenio.publicKey}:linocut-1';
    final coleccion = Event.create(otro,
        kind: 37517,
        content: 'Explore the festival grounds!',
        tags: [
          ['d', 'ren-fest-hunt'],
          ['title', 'Texas Ren Fest Treasure Hunt'],
          ['description', 'Find all the hidden treasures!'],
          ['image', 'https://blossom.primal.net/banner.jpg'],
          ['g', 'u4x'],
          ['g', 'u4xs'],
          ['theme', 'adventure'],
          ['map', 'adventure'],
          ['a', coord],
          ['a', coordFtf, 'wss://relay.example'],
        ],
        createdAt: ahora + 16);
    expect((await publicar(cOtro, coleccion))[2], isTrue);

    var pedido = await pedir(cLector, 'tesoros', {
      'kinds': [37516],
      '#g': ['u4xsu6ry']
    });
    expect(
        pedido.eventos.map((e) => e['id']).toSet(), {tesoro2.id, tesoroFtf.id});
    pedido = await pedir(cLector, 'logs', {
      'kinds': [7516],
      '#a': [coord]
    });
    expect(pedido.eventos.map((e) => e['id']), [log.id]);
    pedido = await pedir(cLector, 'hilo', {
      'kinds': [1111],
      '#A': [coord]
    });
    expect(pedido.eventos.map((e) => e['id']).toSet(), {dnf.id, retiro.id});
    pedido = await pedir(cLector, 'coleccion', {
      'kinds': [37517],
      '#a': [coordFtf]
    });
    expect(pedido.eventos.map((e) => e['id']), [coleccion.id]);
    print('CC: tesoro reemplaza, log verificado, dnf/retiro '
        'y colección OK');

    // Rechazos: no se guardan ni pisan la ficha válida.
    List<List<String>> sin(String nombre) =>
        tagsTesoro('X').where((t) => t[0] != nombre).toList();
    List<List<String>> con(String nombre, List<String> tag) =>
        [for (final t in tagsTesoro('X')) t[0] == nombre ? tag : t];
    final pruebaOtro = prueba(otro, naddr, ahora + 17);
    final naddrOtro = encodeNaddr('linocut-1', duenio.publicKey, 37516);
    final pruebaOtroTesoro = prueba(buscadora, naddrOtro, ahora + 18);
    final pruebaTocada = pruebaBuscadora.toJson()
      ..['content'] = 'Geocache verification for otro';
    final invalidos = <(String, NostrKeys, int, String, List<List<String>>)>[
      ('37516 sin d', duenio, 37516, '', sin('d')),
      ('37516 sin name', duenio, 37516, '', sin('name')),
      ('37516 sin g', duenio, 37516, '', sin('g')),
      ('37516 sin D', duenio, 37516, '', sin('D')),
      ('37516 sin T', duenio, 37516, '', sin('T')),
      ('37516 sin S', duenio, 37516, '', sin('S')),
      ('37516 D fuera de rango', duenio, 37516, '', con('D', ['D', '6'])),
      ('37516 S desconocido', duenio, 37516, '', con('S', ['S', 'enorme'])),
      (
        '37516 geohash roto',
        duenio,
        37516,
        '',
        [
          ...sin('g'),
          ['g', 'ailo']
        ]
      ),
      (
        '37516 geohash repetido',
        duenio,
        37516,
        '',
        [
          ...tagsTesoro('X'),
          ['g', 'u4x']
        ]
      ),
      (
        '37516 geohash no prefijo',
        duenio,
        37516,
        '',
        [
          ...sin('g'),
          ['g', 'u4x'],
          ['g', 'ezjmg']
        ]
      ),
      (
        '37516 dos mission',
        duenio,
        37516,
        '',
        [
          ...tagsTesoro('X'),
          ['mission', 'una'],
          ['mission', 'otra'],
        ]
      ),
      (
        '37516 r no ws',
        duenio,
        37516,
        '',
        con('r', ['r', 'https://relay.example'])
      ),
      (
        '37516 verification no hex',
        duenio,
        37516,
        '',
        con('verification', ['verification', 'no-hex'])
      ),
      (
        '37516 first-to-find sin verification',
        duenio,
        37516,
        '',
        [
          ...sin('verification'),
          ['n', 'first-to-find']
        ]
      ),
      (
        '37516 F sin first-to-find',
        duenio,
        37516,
        '',
        [
          ...tagsTesoro('X'),
          ['F', buscadora.publicKey]
        ]
      ),
      ('7516 sin a', buscadora, 7516, 'Found!', []),
      (
        '7516 a otro kind',
        buscadora,
        7516,
        'Found!',
        [
          ['a', '30023:${duenio.publicKey}:articulo']
        ]
      ),
      (
        '7516 prueba de otro finder',
        buscadora,
        7516,
        'Found!',
        [
          ['a', coord],
          ['verification', jsonEncode(pruebaOtro.toJson())],
        ]
      ),
      (
        '7516 prueba de otro tesoro',
        buscadora,
        7516,
        'Found!',
        [
          ['a', coord],
          ['verification', jsonEncode(pruebaOtroTesoro.toJson())],
        ]
      ),
      (
        '7516 prueba firma tocada',
        buscadora,
        7516,
        'Found!',
        [
          ['a', coord],
          ['verification', jsonEncode(pruebaTocada)],
        ]
      ),
      (
        '7517 content no nombra finder',
        claveVerificacion,
        7517,
        'Geocache verification for ${encodeNpub(otro.publicKey)}',
        [
          ['a', '${buscadora.publicKey}:$naddr']
        ]
      ),
      (
        '7517 a sin naddr',
        claveVerificacion,
        7517,
        'Geocache verification for ${encodeNpub(buscadora.publicKey)}',
        [
          ['a', '${buscadora.publicKey}:$coord']
        ]
      ),
      ('1111 t de log desconocido', otro, 1111, 'nota', tagsLog('magia')),
      ('1111 archived ajeno', otro, 1111, 'retiro', tagsLog('archived')),
      (
        '37517 sin a',
        otro,
        37517,
        '',
        [
          ['d', 'coleccion-x'],
          ['title', 'X'],
        ]
      ),
      (
        '37517 tesoro repetido',
        otro,
        37517,
        '',
        [
          ['d', 'coleccion-x'],
          ['title', 'X'],
          ['a', coord],
          ['a', coord],
        ]
      ),
      (
        '37517 theme desconocido',
        otro,
        37517,
        '',
        [
          ['d', 'coleccion-x'],
          ['title', 'X'],
          ['theme', 'neon'],
          ['a', coord],
        ]
      ),
    ];
    for (final (i, (nombre, claves, kind, content, tags))
        in invalidos.indexed) {
      final ev = Event.create(claves,
          kind: kind, content: content, tags: tags, createdAt: ahora + 100 + i);
      final ok = await publicar(cLector, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-CC'), reason: nombre);
    }
    print('CC: ${invalidos.length} rechazos sin guardar');

    pedido = await pedir(cLector, 'final', {
      'kinds': [37516, 7516, 37517]
    });
    expect(pedido.eventos.map((e) => e['id']).toSet(),
        {tesoro2.id, tesoroFtf.id, log.id, coleccion.id});

    final info = await rt.info11();
    expect(info['supported_nip_extensions'], contains('CC'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
    print('CC: NIP-11 declara CC en extensiones, sin 65/66');
  });
}
