/// Test NIP-7D por WebSocket: hilos de foro kind 11.
/// Ejemplo de la spec (title + content) en vivo, hilo sin
/// title (es SHOULD, entra igual), hilo con hashtag `t` y
/// mención `p`, respuestas NIP-22 kind 1111 con raíz
/// `E`/`K=11`/`P` y padre igual a la raíz, respuesta
/// anidada sobre otro comentario (padre k=1111, raíz sigue
/// el hilo), REQ por `kinds: [11]`, por `#E` (todo el hilo)
/// y por `#t`. Rechazos sin guardar: content vacío/blanco,
/// title duplicado / vacío / blanco / con salto / con
/// control / con elementos de más / sin valor. Un kind 1
/// con title multilínea no lo toca este validador.
/// NIP-11 declara 7D en extensiones (no 65/66).
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-7D: hilos de foro kind 11', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final carla = ClavesNostr.generar();
    final lector = await rt.conectar();
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cCarla = await rt.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [11, 1111]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    Future<Evento> enVivo(Evento ev, dynamic conn) async {
      expect((await publicar(conn, ev))[2], isTrue, reason: ev.content);
      final m = await lector.siguiente();
      expect(m[0], 'EVENT');
      expect(m[2]['id'], ev.id);
      return ev;
    }

    // Ejemplo de la spec.
    final hilo = await enVivo(
        Evento.crear(ana,
            kind: 11,
            content: 'Good morning',
            tags: [
              ['title', 'GM'],
            ],
            createdAt: ahora),
        cAna);

    // Sin title: SHOULD, no MUST, entra igual.
    final sinTitulo = await enVivo(
        Evento.crear(beto,
            kind: 11,
            content: '¿Alguien probó el relay nuevo?',
            tags: [],
            createdAt: ahora + 1),
        cBeto);

    // Con hashtag y mención.
    final conTags = await enVivo(
        Evento.crear(ana,
            kind: 11,
            content: 'Beto, contá cómo te fue con el foro.',
            tags: [
              ['title', 'Experiencias con el foro'],
              ['t', 'nostr'],
              ['p', beto.publica],
            ],
            createdAt: ahora + 2),
        cAna);

    // Respuesta de primer nivel: raíz = padre = el hilo.
    List<List<String>> ambito(Evento raiz, ClavesNostr autorRaiz,
            {Evento? padre, ClavesNostr? autorPadre}) =>
        [
          ['E', raiz.id, 'wss://relay.example', autorRaiz.publica],
          ['K', '11'],
          ['P', autorRaiz.publica],
          [
            'e',
            (padre ?? raiz).id,
            'wss://relay.example',
            (autorPadre ?? autorRaiz).publica
          ],
          ['k', padre == null ? '11' : '1111'],
          ['p', (autorPadre ?? autorRaiz).publica],
        ];

    final respuesta = await enVivo(
        Evento.crear(beto,
            kind: 1111,
            content: 'Cool beans',
            tags: ambito(hilo, ana),
            createdAt: ahora + 3),
        cBeto);

    // Anidada: padre es el comentario anterior, raíz el hilo.
    final anidada = await enVivo(
        Evento.crear(carla,
            kind: 1111,
            content: 'Totalmente de acuerdo.',
            tags: ambito(hilo, ana, padre: respuesta, autorPadre: beto),
            createdAt: ahora + 4),
        cCarla);
    lector.enviar(['CLOSE', 'vivo']);

    // Lista de hilos y todo el hilo por #E.
    var r = await pedir(lector, 'hilos', {
      'kinds': [11]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {hilo.id, sinTitulo.id, conTags.id});
    r = await pedir(lector, 'hilo-gm', {
      'kinds': [1111],
      '#E': [hilo.id]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {respuesta.id, anidada.id});
    r = await pedir(lector, 'por-t', {
      'kinds': [11],
      '#t': ['nostr']
    });
    expect(r.eventos.map((e) => e['id']), [conTags.id]);

    final invalidos = <(String, Evento)>[];
    var t = ahora + 10;
    void mal(String nombre, List<List<String>> tags,
        {String content = 'texto del hilo'}) {
      invalidos.add((
        nombre,
        Evento.crear(ana,
            kind: 11, content: content, tags: tags, createdAt: t++)
      ));
    }

    mal(
        'content vacío',
        [
          ['title', 'GM']
        ],
        content: '');
    mal(
        'content blanco',
        [
          ['title', 'GM']
        ],
        content: '  \n ');
    mal('title duplicado', [
      ['title', 'Uno'],
      ['title', 'Dos'],
    ]);
    mal('title vacío', [
      ['title', '']
    ]);
    mal('title blanco', [
      ['title', '   ']
    ]);
    mal('title con salto', [
      ['title', 'Primera\nsegunda']
    ]);
    mal('title con control', [
      ['title', 'Con\x01control']
    ]);
    mal('title con elementos de más', [
      ['title', 'GM', 'extra']
    ]);
    mal('title sin valor', [
      ['title']
    ]);

    for (final (nombre, ev) in invalidos) {
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-7D'), reason: nombre);
      print('  rechazo $nombre: ${ok[3]}');
    }

    // El title multilínea de otro kind no es asunto de 7D.
    final nota = Evento.crear(ana,
        kind: 1,
        content: 'Nota común.',
        tags: [
          ['title', 'Primera\nsegunda']
        ],
        createdAt: ahora + 30);
    expect((await publicar(cAna, nota))[2], isTrue);

    // Solo quedaron los hilos válidos.
    r = await pedir(lector, 'todos', {
      'kinds': [11]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {hilo.id, sinTitulo.id, conTags.id});

    final info = await rt.info11();
    print('supported_nip_extensions: '
        '${info['supported_nip_extensions']}');
    expect(info['supported_nip_extensions'], contains('7D'));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
