/// Test NIP-94 metadata de archivos por WebSocket: Ana publica
/// kind 1063 completo (url/m/x/ox/size/dim/magnet/i/blurhash/
/// thumb/image/summary/alt/fallback/service, llega en vivo y se
/// consulta por `#x`/`#m`), Beto publica uno mínimo (solo los
/// cuatro obligatorios) y otro con MIME con parámetros;
/// rechazos sin guardar (sin url/m/x/ox, url no http, MIME en
/// mayúscula, x/ox rotos, url duplicada, size/dim/magnet/i/
/// thumb/fallback/service rotos, fallback repetido o igual a
/// url); NIP-11 declara 94 (no 65/66).
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-94: metadata de archivo kind 1063', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    final hash = 'a' * 64;
    final hashOriginal = 'b' * 64;
    final infohash = 'c' * 40;

    cLector.enviar([
      'REQ',
      'archivos',
      {
        'kinds': [1063]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // 1) Completo, con todos los opcionales de la spec.
    final completo = Evento.crear(ana,
        kind: 1063,
        content: 'Foto del puerto',
        tags: [
          ['url', 'https://example.com/puerto.jpg'],
          ['m', 'image/jpeg'],
          ['x', hash],
          ['ox', hashOriginal],
          ['size', '123456'],
          ['dim', '1920x1080'],
          ['magnet', 'magnet:?xt=urn:btih:$infohash'],
          ['i', infohash],
          ['blurhash', 'LEHV6nWB2yk8pyo0adR*.7kCMdnj'],
          ['thumb', 'https://example.com/puerto-thumb.jpg', 'd' * 64],
          ['image', 'https://example.com/puerto-preview.jpg'],
          ['summary', 'Puerto al atardecer'],
          ['alt', 'Barcos amarrados al atardecer'],
          ['fallback', 'https://mirror.example.com/puerto.jpg'],
          ['service', 'nip96'],
          ['t', 'puerto'],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, completo))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], completo.id);
    print('en vivo archivo: ${vivo[2]['content']}');
    cLector.enviar(['CLOSE', 'archivos']);

    // 2) Mínimo: solo url/m/x/ox; y MIME con parámetros.
    final minimo = Evento.crear(beto,
        kind: 1063,
        content: '',
        tags: [
          ['url', 'https://example.com/notas.txt'],
          ['m', 'text/plain; charset=utf-8'],
          ['x', 'e' * 64],
          ['ox', 'e' * 64],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, minimo))[2], isTrue);

    var r = await pedir(cLector, 'q1', {
      'kinds': [1063],
      '#x': [hash]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {completo.id});
    r = await pedir(cLector, 'q2', {
      'kinds': [1063],
      '#m': ['image/jpeg']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {completo.id});
    r = await pedir(cLector, 'q3', {
      'kinds': [1063],
      '#i': [infohash]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {completo.id});
    print('consultas #x/#m/#i: OK');

    // 3) Rechazos: forma inválida no se guarda.
    List<List<String>> base() => [
          ['url', 'https://example.com/x.bin'],
          ['m', 'application/octet-stream'],
          ['x', 'f' * 64],
          ['ox', 'f' * 64],
        ];
    List<List<String>> sin(String nombre) =>
        base().where((t) => t[0] != nombre).toList();
    List<List<String>> con(List<String> tag) => [...base(), tag];
    List<List<String>> cambia(String nombre, String valor) => [
          for (final t in base())
            if (t[0] == nombre) [nombre, valor] else t
        ];

    final invalidas = <(String, List<List<String>>)>[
      ('sin url', sin('url')),
      ('sin m', sin('m')),
      ('sin x', sin('x')),
      ('sin ox', sin('ox')),
      ('url no http', cambia('url', 'ftp://example.com/x.bin')),
      ('url duplicada', con(['url', 'https://example.com/y.bin'])),
      ('m en mayúscula', cambia('m', 'Image/JPEG')),
      ('m sin subtipo', cambia('m', 'image')),
      ('x roto', cambia('x', 'xyz')),
      ('ox roto', cambia('ox', 'F' * 64)),
      ('size roto', con(['size', '12.5'])),
      ('size negativo', con(['size', '-1'])),
      ('dim rota', con(['dim', '1920*1080'])),
      ('dim cero', con(['dim', '0x1080'])),
      ('magnet sin xt', con(['magnet', 'magnet:?dn=x'])),
      ('i roto', con(['i', 'xyz'])),
      ('blurhash con espacios', con(['blurhash', 'a b'])),
      ('thumb no http', con(['thumb', 'ftp://example.com/t.jpg'])),
      ('thumb hash roto', con(['thumb', 'https://example.com/t.jpg', 'xyz'])),
      ('fallback no http', con(['fallback', 'magnet:?xt=urn:btih:x'])),
      ('fallback igual a url', con(['fallback', 'https://example.com/x.bin'])),
      (
        'fallback repetido',
        [
          ...base(),
          ['fallback', 'https://mirror.example.com/x.bin'],
          ['fallback', 'https://mirror.example.com/x.bin'],
        ]
      ),
      ('service roto', con(['service', 'mi servicio'])),
      ('alt vacío', con(['alt', ''])),
      (
        'size duplicado',
        [
          ...base(),
          ['size', '10'],
          ['size', '11'],
        ]
      ),
    ];
    for (var i = 0; i < invalidas.length; i++) {
      final (nombre, tags) = invalidas[i];
      final ev = Evento.crear(ana,
          kind: 1063, content: 'x', tags: tags, createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-94'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q4', {
      'kinds': [1063]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {completo.id, minimo.id});

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(94));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
