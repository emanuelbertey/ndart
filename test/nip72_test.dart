/// Test NIP-72 por WebSocket: comunidad 34550 (definición
/// completa de la spec, reemplazo por autor+`d`), post
/// 1111 de primer nivel con raíz `A`/`K=34550`, aprobación
/// 4550 de moderador y de cualquiera (la spec deja al
/// cliente decidir qué aprobaciones honra), aprobación
/// solo-`a` de un direccionable sin embebido, `e`+`a` con
/// embebido y cross-post a dos comunidades; filtros `#a`/
/// `#e`. Rechazos sin guardar: definición sin `d`/duplicado,
/// `name`/`image`/`p` moderador/`relay` mal formados o
/// repetidos, y aprobación sin `a` de comunidad, sin post,
/// `e`/`p`/`k` mal formados o que no coinciden, embebido
/// ausente con `e`, no JSON, de otro id/autor, con firma
/// mala o protegido. NIP-11 declara 72 (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-72: comunidades moderadas 34550/4550', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final duena = NostrKeys.generate();
    final mod = NostrKeys.generate();
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cDuena = await rt.conectar();
    final cMod = await rt.conectar();
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();
    final coord = '34550:${duena.publicKey}:dart';
    final coord2 = '34550:${beto.publicKey}:rust';

    List<List<String>> definicion({String nombre = 'Dart en español'}) => [
          ['d', 'dart'],
          ['name', nombre],
          ['description', 'Comunidad de Dart y Nostr'],
          ['image', 'https://ejemplo.org/dart.png', '256x256'],
          ['rules', 'Sin spam'],
          ['p', duena.publicKey, 'wss://relay.ejemplo.org', 'moderator'],
          ['p', mod.publicKey, '', 'moderator'],
          ['relay', 'wss://relay.ejemplo.org', 'requests'],
          ['relay', 'wss://relay.ejemplo.org', 'approvals'],
          ['relay', 'wss://otro.ejemplo.org'],
        ];

    // Definición en vivo y guardada.
    cLector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [34550]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');
    final def1 = Event.create(duena,
        kind: 34550, content: '', tags: definicion(), createdAt: ahora);
    expect((await publicar(cDuena, def1))[2], isTrue);
    var m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], def1.id);
    cLector.enviar(['CLOSE', 'vivo']);

    // Reemplazo por autor+d: queda solo la versión nueva.
    final def2 = Event.create(duena,
        kind: 34550,
        content: '',
        tags: definicion(nombre: 'Dart y Nostr'),
        createdAt: ahora + 10);
    expect((await publicar(cDuena, def2))[2], isTrue);
    var r = await pedir(cLector, 'q-def', {
      'kinds': [34550],
      '#d': ['dart']
    });
    expect(r.eventos.map((e) => e['id']), [def2.id]);

    // Segunda comunidad (para cross-post).
    final defBeto = Event.create(beto,
        kind: 34550,
        content: '',
        tags: [
          ['d', 'rust'],
          ['name', 'Rust'],
          ['p', beto.publicKey, '', 'moderator'],
        ],
        createdAt: ahora);
    expect((await publicar(cBeto, defBeto))[2], isTrue);

    // Post de primer nivel NIP-22 acotado a la comunidad.
    final post = Event.create(ana,
        kind: 1111,
        content: '¡Hola!',
        tags: [
          ['A', coord, 'wss://relay.ejemplo.org'],
          ['a', coord, 'wss://relay.ejemplo.org'],
          ['P', duena.publicKey],
          ['p', duena.publicKey],
          ['K', '34550'],
          ['k', '34550'],
        ],
        createdAt: ahora + 20);
    expect((await publicar(cAna, post))[2], isTrue);

    // Aprobación del moderador, con el post embebido.
    final aprobacion = Event.create(mod,
        kind: 4550,
        content: jsonEncode(post.toJson()),
        tags: [
          ['a', coord, 'wss://relay.ejemplo.org'],
          ['e', post.id, 'wss://relay.ejemplo.org'],
          ['p', ana.publicKey],
          ['k', '1111'],
        ],
        createdAt: ahora + 21);
    expect((await publicar(cMod, aprobacion))[2], isTrue);

    // Cualquiera puede aprobar; el cliente decide si honra.
    final aprobacionBeto = Event.create(beto,
        kind: 4550,
        content: jsonEncode(post.toJson()),
        tags: [
          ['a', coord],
          ['a', coord2],
          ['e', post.id],
          ['p', ana.publicKey],
          ['k', '1111'],
        ],
        createdAt: ahora + 22);
    expect((await publicar(cBeto, aprobacionBeto))[2], isTrue);

    // Aprobación solo-a de un direccionable: sin embebido
    // autoriza cambios futuros; e+a embebe la versión.
    final articulo = Event.create(ana,
        kind: 30023,
        content: 'Texto',
        tags: [
          ['d', 'guia'],
          ['title', 'Guía'],
        ],
        createdAt: ahora + 23);
    expect((await publicar(cAna, articulo))[2], isTrue);
    final coordArt = '30023:${ana.publicKey}:guia';
    final aprobacionA = Event.create(mod,
        kind: 4550,
        content: '',
        tags: [
          ['a', coord],
          ['a', coordArt],
          ['p', ana.publicKey],
          ['k', '30023'],
        ],
        createdAt: ahora + 24);
    expect((await publicar(cMod, aprobacionA))[2], isTrue);
    final aprobacionEA = Event.create(mod,
        kind: 4550,
        content: jsonEncode(articulo.toJson()),
        tags: [
          ['a', coord],
          ['a', coordArt],
          ['e', articulo.id],
          ['p', ana.publicKey],
          ['k', '30023'],
        ],
        createdAt: ahora + 25);
    expect((await publicar(cMod, aprobacionEA))[2], isTrue);

    // Filtros: aprobaciones de la comunidad y del post.
    r = await pedir(cLector, 'q-apr', {
      'kinds': [4550],
      '#a': [coord]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {aprobacion.id, aprobacionBeto.id, aprobacionA.id, aprobacionEA.id});
    r = await pedir(cLector, 'q-e', {
      'kinds': [4550],
      '#e': [post.id]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {aprobacion.id, aprobacionBeto.id});

    // Rechazos: nada de esto se guarda.
    final protegido = Event.create(ana,
        kind: 1,
        content: 'secreto',
        tags: [
          ['-']
        ],
        createdAt: ahora + 30);
    final firmaMala = {...post.toJson(), 'sig': '0' * 128};
    List<List<String>> aprTags(
            {List<List<String>>? extra, bool sinComunidad = false}) =>
        [
          if (!sinComunidad) ['a', coord],
          ['e', post.id],
          ['p', ana.publicKey],
          ['k', '1111'],
          ...?extra,
        ];
    final invalidos = <(String, Event)>[
      (
        'definición sin d',
        Event.create(duena,
            kind: 34550,
            content: '',
            tags: [
              ['name', 'Sin d']
            ],
            createdAt: ahora + 40)
      ),
      (
        'definición d duplicado',
        Event.create(duena,
            kind: 34550,
            content: '',
            tags: [
              ['d', 'dart'],
              ['d', 'otra']
            ],
            createdAt: ahora + 41)
      ),
      (
        'name duplicado',
        Event.create(duena,
            kind: 34550,
            content: '',
            tags: [
              ['d', 'x1'],
              ['name', 'Uno'],
              ['name', 'Dos']
            ],
            createdAt: ahora + 42)
      ),
      (
        'image no URL',
        Event.create(duena,
            kind: 34550,
            content: '',
            tags: [
              ['d', 'x2'],
              ['image', 'dart.png']
            ],
            createdAt: ahora + 43)
      ),
      (
        'image dimensiones malas',
        Event.create(duena,
            kind: 34550,
            content: '',
            tags: [
              ['d', 'x3'],
              ['image', 'https://ejemplo.org/d.png', '256']
            ],
            createdAt: ahora + 44)
      ),
      (
        'moderador no hex',
        Event.create(duena,
            kind: 34550,
            content: '',
            tags: [
              ['d', 'x4'],
              ['p', 'no-hex', '', 'moderator']
            ],
            createdAt: ahora + 45)
      ),
      (
        'moderador marca admin',
        Event.create(duena,
            kind: 34550,
            content: '',
            tags: [
              ['d', 'x5'],
              ['p', mod.publicKey, '', 'admin']
            ],
            createdAt: ahora + 46)
      ),
      (
        'moderador repetido',
        Event.create(duena,
            kind: 34550,
            content: '',
            tags: [
              ['d', 'x6'],
              ['p', mod.publicKey, '', 'moderator'],
              ['p', mod.publicKey, '', 'moderator']
            ],
            createdAt: ahora + 47)
      ),
      (
        'relay http',
        Event.create(duena,
            kind: 34550,
            content: '',
            tags: [
              ['d', 'x7'],
              ['relay', 'https://relay.ejemplo.org', 'requests']
            ],
            createdAt: ahora + 48)
      ),
      (
        'relay marca mala',
        Event.create(duena,
            kind: 34550,
            content: '',
            tags: [
              ['d', 'x8'],
              ['relay', 'wss://relay.ejemplo.org', 'chat']
            ],
            createdAt: ahora + 49)
      ),
      (
        'relay repetido',
        Event.create(duena,
            kind: 34550,
            content: '',
            tags: [
              ['d', 'x9'],
              ['relay', 'wss://relay.ejemplo.org', 'requests'],
              ['relay', 'wss://relay.ejemplo.org', 'requests']
            ],
            createdAt: ahora + 50)
      ),
      (
        'aprobación sin comunidad',
        Event.create(mod,
            kind: 4550,
            content: jsonEncode(post.toJson()),
            tags: aprTags(sinComunidad: true),
            createdAt: ahora + 51)
      ),
      (
        'comunidad sin d en coordenada',
        Event.create(mod,
            kind: 4550,
            content: jsonEncode(post.toJson()),
            tags: [
              ['a', '34550:${duena.publicKey}:'],
              ['e', post.id],
              ['p', ana.publicKey],
            ],
            createdAt: ahora + 52)
      ),
      (
        'comunidad repetida',
        Event.create(mod,
            kind: 4550,
            content: jsonEncode(post.toJson()),
            tags: aprTags(extra: [
              ['a', coord]
            ]),
            createdAt: ahora + 53)
      ),
      (
        'sin e ni a de post',
        Event.create(mod,
            kind: 4550,
            content: '',
            tags: [
              ['a', coord],
              ['p', ana.publicKey],
            ],
            createdAt: ahora + 54)
      ),
      (
        'e no hex',
        Event.create(mod,
            kind: 4550,
            content: jsonEncode(post.toJson()),
            tags: [
              ['a', coord],
              ['e', 'xyz'],
              ['p', ana.publicKey],
            ],
            createdAt: ahora + 55)
      ),
      (
        'dos e',
        Event.create(mod,
            kind: 4550,
            content: jsonEncode(post.toJson()),
            tags: aprTags(extra: [
              ['e', articulo.id]
            ]),
            createdAt: ahora + 56)
      ),
      (
        'sin p autor',
        Event.create(mod,
            kind: 4550,
            content: jsonEncode(post.toJson()),
            tags: [
              ['a', coord],
              ['e', post.id],
            ],
            createdAt: ahora + 57)
      ),
      (
        'p no hex',
        Event.create(mod,
            kind: 4550,
            content: jsonEncode(post.toJson()),
            tags: [
              ['a', coord],
              ['e', post.id],
              ['p', 'ana'],
            ],
            createdAt: ahora + 58)
      ),
      (
        'k no numérico',
        Event.create(mod,
            kind: 4550,
            content: jsonEncode(post.toJson()),
            tags: [
              ['a', coord],
              ['e', post.id],
              ['p', ana.publicKey],
              ['k', 'nota'],
            ],
            createdAt: ahora + 59)
      ),
      (
        'k no coincide con a de post',
        Event.create(mod,
            kind: 4550,
            content: '',
            tags: [
              ['a', coord],
              ['a', coordArt],
              ['p', ana.publicKey],
              ['k', '1111'],
            ],
            createdAt: ahora + 60)
      ),
      (
        'content vacío con e',
        Event.create(mod,
            kind: 4550, content: '', tags: aprTags(), createdAt: ahora + 61)
      ),
      (
        'content no JSON',
        Event.create(mod,
            kind: 4550,
            content: 'aprobado!',
            tags: aprTags(),
            createdAt: ahora + 62)
      ),
      (
        'embebido de otro id',
        Event.create(mod,
            kind: 4550,
            content: jsonEncode(articulo.toJson()),
            tags: aprTags(),
            createdAt: ahora + 63)
      ),
      (
        'embebido de otro autor que p',
        Event.create(mod,
            kind: 4550,
            content: jsonEncode(post.toJson()),
            tags: [
              ['a', coord],
              ['e', post.id],
              ['p', beto.publicKey],
              ['k', '1111'],
            ],
            createdAt: ahora + 64)
      ),
      (
        'embebido con firma mala',
        Event.create(mod,
            kind: 4550,
            content: jsonEncode(firmaMala),
            tags: aprTags(),
            createdAt: ahora + 65)
      ),
      (
        'embebido protegido',
        Event.create(mod,
            kind: 4550,
            content: jsonEncode(protegido.toJson()),
            tags: [
              ['a', coord],
              ['e', protegido.id],
              ['p', ana.publicKey],
              ['k', '1'],
            ],
            createdAt: ahora + 66)
      ),
      (
        'a de post direccionable sin d',
        Event.create(mod,
            kind: 4550,
            content: '',
            tags: [
              ['a', coord],
              ['a', '30023:${ana.publicKey}:'],
              ['p', ana.publicKey],
            ],
            createdAt: ahora + 67)
      ),
    ];
    for (final (nombre, ev) in invalidos) {
      final ok = await publicar(cMod, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-72'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    // Solo quedaron los válidos.
    r = await pedir(cLector, 'q-todo', {
      'kinds': [34550, 4550]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {
      def2.id,
      defBeto.id,
      aprobacion.id,
      aprobacionBeto.id,
      aprobacionA.id,
      aprobacionEA.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(72));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
