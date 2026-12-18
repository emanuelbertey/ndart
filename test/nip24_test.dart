/// Test NIP-24 por WebSocket: perfil kind 0 completo
/// (display_name/website/banner/bot/birthday) llega en vivo y
/// reemplaza al anterior; birthday parcial y campos deprecados
/// displayName/username se aceptan; nota con tag t minúscula
/// y r http(s) se consulta por #t; estado 30315 con r
/// spotify: sigue entrando (sentido NIP-38). Rechazos sin
/// guardar ni pisar el perfil válido: kind 0 no JSON / no
/// objeto, campo texto no string, website/banner/picture no
/// URL, bot no booleano, birthday no objeto / clave extra /
/// mes 13 / 30 de febrero / año no entero, t con espacio /
/// vacío, r no http(s). Hashtag con mayúsculas entra y se
/// busca por #t en cualquier capitalización (regresión
/// auditoría nostr.watch 2026-12-17). NIP-11 declara 24 (no 65/66).
import 'dart:convert';

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-24: metadata kind 0 y tags t/r', () async {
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
      'perfiles',
      {
        'kinds': [0]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // 1) Perfil completo con los campos extra de NIP-24.
    final perfil = Event.create(ana,
        kind: 0,
        content: jsonEncode({
          'name': 'ana',
          'display_name': 'Ana 🌻',
          'about': 'primera usuaria',
          'picture': 'https://example.com/ana.png',
          'website': 'https://example.com',
          'banner': 'https://example.com/banner.jpg',
          'bot': false,
          'birthday': {'year': 1990, 'month': 5, 'day': 17},
          'nip05': 'ana@example.com',
          'campo_futuro': {'lo': 'que sea'},
        }),
        createdAt: ahora);
    expect((await publicar(cAna, perfil))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], perfil.id);
    print('en vivo perfil: ${vivo[2]['content']}');
    cLector.enviar(['CLOSE', 'perfiles']);

    // 2) Birthday parcial (solo mes/día) y deprecados: entran.
    final perfilBeto = Event.create(beto,
        kind: 0,
        content: jsonEncode({
          'name': 'beto',
          'displayName': 'Beto',
          'username': 'beto',
          'bot': true,
          'birthday': {'month': 12, 'day': 25},
        }),
        createdAt: ahora + 1);
    expect((await publicar(cBeto, perfilBeto))[2], isTrue);

    // 3) Tags genéricos: t minúscula + r web en una nota.
    final nota = Event.create(ana,
        kind: 1,
        content: 'miren esto #nostr',
        tags: [
          ['t', 'nostr'],
          ['r', 'https://example.com/articulo'],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cAna, nota))[2], isTrue);
    var r = await pedir(cLector, 'q1', {
      'kinds': [1],
      '#t': ['nostr']
    });
    expect(r.eventos.map((e) => e['id']), [nota.id]);
    print('nota por #t: ${r.eventos.length}');

    // 4) r con otro sentido (NIP-38): spotify: en 30315 entra.
    final estado = Event.create(ana,
        kind: 30315,
        content: 'Intergalactic - Beastie Boys',
        tags: [
          ['d', 'music'],
          ['r', 'spotify:search:Intergalactic'],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cAna, estado))[2], isTrue);

    // 5) Rechazos: no se guardan ni pisan el perfil de Ana.
    final invalidos = <(String, int, String, List<List<String>>)>[
      ('kind0 no JSON', 0, 'hola', []),
      ('kind0 no objeto', 0, '["ana"]', []),
      ('name no string', 0, '{"name": 42}', []),
      ('display_name no string', 0, '{"display_name": true}', []),
      ('website no URL', 0, '{"website": "example.com"}', []),
      ('banner no http', 0, '{"banner": "ftp://example.com/b.jpg"}', []),
      ('picture no URL', 0, '{"picture": "ana.png"}', []),
      ('bot no booleano', 0, '{"bot": "si"}', []),
      ('birthday no objeto', 0, '{"birthday": "1990-05-17"}', []),
      (
        'birthday clave extra',
        0,
        '{"birthday": {"year": 1990, "hour": 3}}',
        []
      ),
      ('birthday mes 13', 0, '{"birthday": {"month": 13}}', []),
      (
        'birthday 30 de febrero',
        0,
        '{"birthday": {"year": 1990, "month": 2, "day": 30}}',
        []
      ),
      ('birthday año no entero', 0, '{"birthday": {"year": 1990.5}}', []),
      (
        't con espacio',
        1,
        'hola',
        [
          ['t', 'fin de año']
        ]
      ),
      (
        't vacío',
        1,
        'hola',
        [
          ['t', '']
        ]
      ),
      (
        'r no http',
        1,
        'hola',
        [
          ['r', 'example.com']
        ]
      ),
      (
        'r ws',
        1,
        'hola',
        [
          ['r', 'wss://relay.example.com']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, kind, content, tags) = invalidos[i];
      final ev = Event.create(ana,
          kind: kind, content: content, tags: tags, createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-24'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    // El perfil válido de Ana sigue siendo el guardado.
    r = await pedir(cLector, 'q2', {
      'kinds': [0],
      'authors': [ana.publicKey]
    });
    expect(r.eventos.map((e) => e['id']), [perfil.id]);
    r = await pedir(cLector, 'q3', {
      'kinds': [1]
    });
    expect(r.eventos.map((e) => e['id']), [nota.id]);

    // 6) Hashtag con mayúsculas: entra (NIP-24 obliga al
    // cliente, no a rechazar en el relay) y #t lo encuentra
    // en minúscula y en mayúscula.
    final notaMayus = Event.create(ana,
        kind: 1,
        content: 'hola #Bitcoin',
        tags: [
          ['t', 'Bitcoin']
        ],
        createdAt: ahora + 40);
    expect((await publicar(cAna, notaMayus))[2], isTrue);
    for (final valor in ['bitcoin', 'Bitcoin', 'BITCOIN']) {
      r = await pedir(cLector, 'q-$valor', {
        'kinds': [1],
        '#t': [valor]
      });
      expect(r.eventos.map((e) => e['id']), [notaMayus.id],
          reason: '#t $valor');
    }

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(24));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
