/// Test NIP-B0 por WebSocket: marcador web 39701 de la
/// spec (d sin https, title/published_at/t) en vivo,
/// edición con mismo d reemplaza conservando
/// published_at, marcador http con esquema completo,
/// mínimo con content vacío, otro autor con el mismo d
/// coexiste, comentario 1111 raíz A/K=39701, filtros
/// #d/#t. Rechazos sin guardar ni pisar lo válido:
/// d con https://, d con //, host en mayúscula, d con
/// credenciales, d sin host, puerto inválido, sin d,
/// dos d, title repetido/vacío, published_at no
/// numérico / futuro, t repetido. NIP-11 declara B0 en
/// extensiones (no 65/66).
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-B0: marcadores web 39701', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final lector = await rt.conectar();
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [39701, 1111]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    Future<Evento> enVivo(Evento ev, dynamic conn) async {
      expect((await publicar(conn, ev))[2], isTrue);
      final m = await lector.siguiente();
      expect(m[0], 'EVENT');
      expect(m[2]['id'], ev.id);
      return ev;
    }

    // Ejemplo de la spec: https implícito en el d.
    final marcador = await enVivo(
        Evento.crear(ana,
            kind: 39701,
            content: 'A marvelous insight by Alice about the '
                'nature of blogs and posts.',
            tags: [
              ['d', 'alice.blog/post'],
              ['published_at', '${ahora - 3600}'],
              ['title', 'Blog insights by Alice'],
              ['t', 'post'],
              ['t', 'insight'],
            ],
            createdAt: ahora),
        cAna);

    // Otro esquema conserva la URI completa.
    final http = await enVivo(
        Evento.crear(ana,
            kind: 39701,
            content: '',
            tags: [
              ['d', 'http://example.com:8080/viejo?x=1#seccion'],
              ['t', 'archivo'],
            ],
            createdAt: ahora + 1),
        cAna);

    // Mínimo: solo d, content vacío (la spec lo permite).
    final minimo = await enVivo(
        Evento.crear(beto,
            kind: 39701,
            content: '',
            tags: [
              ['d', 'example.org']
            ],
            createdAt: ahora + 2),
        cBeto);

    // Mismo d, otro autor: direccionable por autor, coexiste.
    final deBeto = await enVivo(
        Evento.crear(beto,
            kind: 39701,
            content: 'También lo guardé',
            tags: [
              ['d', 'alice.blog/post'],
              ['t', 'post'],
            ],
            createdAt: ahora + 3),
        cBeto);

    // Respuesta: comentario NIP-22 raíz A/K=39701.
    final coordenada = '39701:${ana.publica}:alice.blog/post';
    final comentario = await enVivo(
        Evento.crear(beto,
            kind: 1111,
            content: 'Buenísimo',
            tags: [
              ['A', coordenada],
              ['K', '39701'],
              ['P', ana.publica],
              ['a', coordenada],
              ['k', '39701'],
              ['p', ana.publica],
            ],
            createdAt: ahora + 4),
        cBeto);
    lector.enviar(['CLOSE', 'vivo']);

    // Editar (mismo d, más nuevo) reemplaza; published_at
    // queda el de la primera publicación.
    final editado = Evento.crear(ana,
        kind: 39701,
        content: 'Descripción corregida',
        tags: [
          ['d', 'alice.blog/post'],
          ['published_at', '${ahora - 3600}'],
          ['title', 'Blog insights by Alice'],
          ['t', 'post'],
        ],
        createdAt: ahora + 5);
    expect((await publicar(cAna, editado))[2], isTrue);

    var r = await pedir(lector, 'por-d', {
      'kinds': [39701],
      '#d': ['alice.blog/post']
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {editado.id, deBeto.id});
    r = await pedir(lector, 'por-t', {
      'kinds': [39701],
      '#t': ['archivo']
    });
    expect(r.eventos.map((e) => e['id']), [http.id]);
    r = await pedir(lector, 'hilo', {
      'kinds': [1111],
      '#A': [coordenada]
    });
    expect(r.eventos.map((e) => e['id']), [comentario.id]);

    final invalidos = <(String, Evento)>[];
    var t = ahora + 10;
    void mal(String nombre, List<List<String>> tags,
        {String content = 'x', int? creado}) {
      invalidos.add((
        nombre,
        Evento.crear(ana,
            kind: 39701, content: content, tags: tags, createdAt: creado ?? t++)
      ));
    }

    mal('d con https://', [
      ['d', 'https://alice.blog/post']
    ]);
    mal('d con //', [
      ['d', '//alice.blog/post']
    ]);
    mal('host en mayúscula', [
      ['d', 'Alice.Blog/post']
    ]);
    mal('d con credenciales', [
      ['d', 'http://ana:secreto@example.com/']
    ]);
    mal('d sin host', [
      ['d', '/solo/ruta']
    ]);
    mal('d palabra suelta con guión inicial', [
      ['d', '-no-es-host.example/post']
    ]);
    mal('puerto inválido', [
      ['d', 'example.com:99999/post']
    ]);
    mal('sin d', [
      ['title', 'Sin URI']
    ]);
    mal('dos d', [
      ['d', 'example.com/a'],
      ['d', 'example.com/b'],
    ]);
    mal('title repetido', [
      ['d', 'example.com/a'],
      ['title', 'Uno'],
      ['title', 'Dos'],
    ]);
    mal('title vacío', [
      ['d', 'example.com/a'],
      ['title', '  '],
    ]);
    mal('published_at no numérico', [
      ['d', 'example.com/a'],
      ['published_at', 'ayer'],
    ]);
    mal('published_at futuro', [
      ['d', 'example.com/a'],
      ['published_at', '${ahora + 7200}'],
    ]);
    mal('t repetido', [
      ['d', 'example.com/a'],
      ['t', 'post'],
      ['t', 'post'],
    ]);

    for (final (nombre, ev) in invalidos) {
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-B0'), reason: nombre);
      print('  rechazo $nombre: ${ok[3]}');
    }

    // Solo quedaron los válidos vigentes (el marcador
    // original fue reemplazado por la edición).
    r = await pedir(lector, 'todos', {
      'kinds': [39701]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {editado.id, http.id, minimo.id, deBeto.id});
    expect(r.eventos.map((e) => e['id']), isNot(contains(marcador.id)));

    final info = await rt.info11();
    print('supported_nip_extensions: '
        '${info['supported_nip_extensions']}');
    expect(info['supported_nip_extensions'], contains('B0'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
