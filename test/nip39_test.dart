/// Test NIP-39 identidades externas por WebSocket: Ana publica
/// su kind 10011 con los reclamos del ejemplo de la spec
/// (github/twitter/mastodon/telegram) más bluesky, discord, una
/// plataforma desconocida y un tag `i` con valor extra; llega en
/// vivo y se consulta por kind/autor y por filtro `#i`. La lista
/// nueva reemplaza a la anterior (reemplazable) y una sin tags
/// `i` retira los reclamos. Beto publica mastodon con puerto.
/// Un tag `i` en una nota kind 1 (NIP-73) no se toca. Rechazos
/// sin guardar ni pisar la lista válida: content no vacío, tag
/// `i` sin prueba/sin `:`/identidad vacía/plataforma con
/// mayúscula, usuario o prueba rotos en cada plataforma de la
/// spec y reclamo repetido (también cambiando el caso); NIP-11
/// declara 39 (no 65/66).
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-39: reclamos, reemplazo, retiro y filtro #i', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = NostrKeys.generate();
    final beto = NostrKeys.generate();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'identidades',
      {
        'kinds': [10011]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // Ejemplo de la spec + bluesky/discord/desconocida/extra.
    final completa = Event.create(ana,
        kind: 10011,
        content: '',
        tags: [
          ['i', 'github:semisol', '9721ce4ee4fceb91c9711ca2a6c9a5ab'],
          ['i', 'twitter:semisol_public', '1619358434134196225', 'extra'],
          ['i', 'mastodon:bitcoinhackers.org/@semisol', '109775066355589974'],
          ['i', 'telegram:1087295469', 'nostrdirectory/770'],
          ['i', 'bluesky:alice.bsky.social', '3jzfcijpj2z2a'],
          [
            'i',
            'discord:alice_42',
            '111111111111111111/222222222222222222/333333333333333333'
          ],
          ['i', 'codeberg:alice', 'prueba-123'],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, completa))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], completa.id);
    print('en vivo kind 10011 con 7 reclamos: OK');
    cLector.enviar(['CLOSE', 'identidades']);

    // Beto: mastodon con puerto en la instancia.
    final deBeto = Event.create(beto,
        kind: 10011,
        content: '',
        tags: [
          ['i', 'mastodon:example.com:8443/@beto', '109775066355589975'],
          ['i', 'github:beto-dev', 'aabbccddeeff00112233445566778899'],
        ],
        createdAt: ahora + 10);
    expect((await publicar(cBeto, deBeto))[2], isTrue);

    var r = await pedir(cLector, 'q1', {
      'kinds': [10011],
      '#i': ['github:semisol']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {completa.id});
    r = await pedir(cLector, 'q2', {
      'kinds': [10011],
      'authors': [beto.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {deBeto.id});
    print('filtros #i y autor: OK');

    // Tag i en kind 1 es NIP-73, no se valida como NIP-39.
    final nota = Event.create(ana,
        kind: 1,
        content: 'leyendo este libro',
        tags: [
          ['i', 'isbn:9788401032715'],
          ['k', 'isbn']
        ],
        createdAt: ahora + 20);
    expect((await publicar(cAna, nota))[2], isTrue);

    // Reemplazo: la lista nueva pisa a la anterior.
    final actualizada = Event.create(ana,
        kind: 10011,
        content: '',
        tags: [
          ['i', 'github:semisol', '0123456789abcdef0123456789abcdef'],
        ],
        createdAt: ahora + 30);
    expect((await publicar(cAna, actualizada))[2], isTrue);
    r = await pedir(cLector, 'q3', {
      'kinds': [10011],
      'authors': [ana.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {actualizada.id});
    print('reemplazo de lista 10011: OK');

    // Rechazos: forma inválida no se guarda ni pisa la válida.
    List<List<String>> con(List<String> tag) => [
          ['i', 'github:semisol', '9721ce4ee4fceb91c9711ca2a6c9a5ab'],
          tag,
        ];
    final invalidos = <(String, String, List<List<String>>)>[
      ('content no vacío', 'mis identidades', con(['i', 'twitter:ana', '123'])),
      (
        'i sin prueba',
        '',
        [
          ['i', 'github:semisol']
        ]
      ),
      (
        'i sin dos puntos',
        '',
        [
          ['i', 'githubsemisol', '9721ce4e']
        ]
      ),
      (
        'identidad vacía',
        '',
        [
          ['i', 'github:', '9721ce4e']
        ]
      ),
      (
        'plataforma con mayúscula',
        '',
        [
          ['i', 'GitHub:semisol', '9721ce4e']
        ]
      ),
      (
        'github usuario con guión final',
        '',
        [
          ['i', 'github:semisol-', '9721ce4e']
        ]
      ),
      (
        'github prueba no hex',
        '',
        [
          ['i', 'github:semisol', 'no-es-un-gist!']
        ]
      ),
      (
        'twitter usuario con guión',
        '',
        [
          ['i', 'twitter:semi-sol', '1619358434134196225']
        ]
      ),
      (
        'twitter prueba no numérica',
        '',
        [
          ['i', 'twitter:semisol', 'tweet-123']
        ]
      ),
      (
        'mastodon sin @',
        '',
        [
          ['i', 'mastodon:bitcoinhackers.org/semisol', '109775066355589974']
        ]
      ),
      (
        'mastodon puerto roto',
        '',
        [
          ['i', 'mastodon:example.com:99999/@semisol', '109775066355589974']
        ]
      ),
      (
        'telegram identidad no numérica',
        '',
        [
          ['i', 'telegram:semisol', 'nostrdirectory/770']
        ]
      ),
      (
        'telegram prueba sin canal',
        '',
        [
          ['i', 'telegram:1087295469', '770']
        ]
      ),
      (
        'bluesky con @',
        '',
        [
          ['i', 'bluesky:@alice.bsky.social', '3jzfcijpj2z2a']
        ]
      ),
      (
        'bluesky prueba con barra',
        '',
        [
          ['i', 'bluesky:alice.bsky.social', 'post/3jzfcijpj2z2a']
        ]
      ),
      (
        'discord prueba incompleta',
        '',
        [
          ['i', 'discord:alice_42', '111111111111111111/222222222222222222']
        ]
      ),
      (
        'desconocida con espacios',
        '',
        [
          ['i', 'codeberg:alice bob', 'prueba-123']
        ]
      ),
      (
        'reclamo repetido',
        '',
        con(['i', 'github:semisol', '0123456789abcdef0123456789abcdef'])
      ),
      (
        'reclamo repetido con otro caso',
        '',
        con(['i', 'github:SemiSol', '0123456789abcdef0123456789abcdef'])
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, content, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: 10011,
          content: content,
          tags: tags,
          createdAt: ahora + 100 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-39'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }
    r = await pedir(cLector, 'q4', {
      'kinds': [10011],
      'authors': [ana.publicKey]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {actualizada.id});

    // Lista vacía: retira los reclamos de Ana, Beto sigue.
    final retiro = Event.create(ana,
        kind: 10011, content: '', tags: [], createdAt: ahora + 200);
    expect((await publicar(cAna, retiro))[2], isTrue);
    r = await pedir(cLector, 'q5', {
      'kinds': [10011]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {retiro.id, deBeto.id});
    print('retiro con lista vacía: OK');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(39));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
