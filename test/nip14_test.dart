/// Test NIP-14 por WebSocket: nota kind 1 con asunto en
/// vivo, respuesta que replica el asunto con `Re:` y tag
/// `e` al padre (NIP-10), asunto de más de 80 caracteres
/// (la spec lo recomienda corto, no lo exige: entra) y
/// nota sin asunto. Rechazos sin guardar: dos `subject`,
/// sin valor, con elemento de más, vacío, solo espacios y
/// con salto de línea. El `subject` de otro kind (parche
/// NIP-34) no lo toca este validador. NIP-11 declara 14
/// (no 65/66).
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-14: asunto en notas de texto', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final autor = ClavesNostr.generar();
    final otro = ClavesNostr.generar();
    final lector = await rt.conectar();
    final cAutor = await rt.conectar();
    final cOtro = await rt.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    lector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [1]
      }
    ]);
    expect((await lector.siguiente())[0], 'EOSE');

    final raiz = Evento.crear(autor,
        kind: 1,
        content: 'Propongo juntarnos el sábado a revisar el relay.',
        tags: [
          ['subject', 'Juntada del sábado']
        ],
        createdAt: ahora);
    expect((await publicar(cAutor, raiz))[2], isTrue);
    var m = await lector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], raiz.id);
    expect(m[2]['tags'], [
      ['subject', 'Juntada del sábado']
    ]);

    // Respuesta: el cliente replica el asunto adornado.
    final respuesta = Evento.crear(otro,
        kind: 1,
        content: 'Me sumo, llevo mate.',
        tags: [
          ['subject', 'Re: Juntada del sábado'],
          ['e', raiz.id, '', 'root'],
          ['p', autor.publica],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cOtro, respuesta))[2], isTrue);
    m = await lector.siguiente();
    expect(m[2]['id'], respuesta.id);

    // Más de 80 caracteres: recomendado corto, no exigido.
    final largo = Evento.crear(autor,
        kind: 1,
        content: 'Asunto largo pero válido.',
        tags: [
          ['subject', 'a' * 120]
        ],
        createdAt: ahora + 2);
    expect((await publicar(cAutor, largo))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], largo.id);

    final sinAsunto = Evento.crear(autor,
        kind: 1, content: 'Nota común.', createdAt: ahora + 3);
    expect((await publicar(cAutor, sinAsunto))[2], isTrue);
    expect((await lector.siguiente())[2]['id'], sinAsunto.id);
    lector.enviar(['CLOSE', 'vivo']);

    final invalidos = <(String, List<List<String>>)>[
      (
        'dos subject',
        [
          ['subject', 'uno'],
          ['subject', 'dos']
        ]
      ),
      (
        'sin valor',
        [
          ['subject']
        ]
      ),
      (
        'elemento de más',
        [
          ['subject', 'asunto', 'extra']
        ]
      ),
      (
        'vacío',
        [
          ['subject', '']
        ]
      ),
      (
        'solo espacios',
        [
          ['subject', '   ']
        ]
      ),
      (
        'salto de línea',
        [
          ['subject', 'primera\nsegunda']
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, tags) = invalidos[i];
      final ev = Evento.crear(autor,
          kind: 1,
          content: 'no entra: $nombre',
          tags: tags,
          createdAt: ahora + 10 + i);
      final ok = await publicar(cAutor, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-14'), reason: nombre);
    }

    final r = await pedir(lector, 'guardadas', {
      'kinds': [1]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {raiz.id, respuesta.id, largo.id, sinAsunto.id});

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(14));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
