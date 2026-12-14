/// Test NIP-88 encuestas por WebSocket: Ana publica encuesta
/// 1068 singlechoice con relay/endsAt (llega en vivo), Beto y
/// Caro responden 1018 y se consultan por `#e`; encuesta
/// multiplechoice con respuesta de dos opciones; encuesta sin
/// polltype (vale singlechoice); rechazos sin guardar (sin
/// pregunta, una sola opción, opción rota/repetida, relay no
/// ws, polltype roto/duplicado, endsAt roto/pasado, respuesta
/// sin e/con dos e/e roto/hint no ws/sin response/response
/// roto); NIP-11 declara 88 (no 65/66).
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-88: encuesta 1068 y respuestas 1018', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final caro = ClavesNostr.generar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cCaro = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'encuestas',
      {
        'kinds': [1068]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // 1) Encuesta singlechoice (ejemplo de la spec).
    final encuesta = Evento.crear(ana,
        kind: 1068,
        content: 'Pineapple on pizza',
        tags: [
          ['option', 'qj518h583', 'Yay'],
          ['option', 'gga6cdnqj', 'Nay'],
          ['relay', rt.url],
          ['polltype', 'singlechoice'],
          ['endsAt', '${ahora + 3600}'],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, encuesta))[2], isTrue);
    final vivo = await cLector.siguiente();
    expect(vivo[0], 'EVENT');
    expect(vivo[2]['id'], encuesta.id);
    print('en vivo encuesta: ${vivo[2]['content']}');
    cLector.enviar(['CLOSE', 'encuestas']);

    // 2) Respuestas de Beto y Caro; consulta por #e.
    final votoBeto = Evento.crear(beto,
        kind: 1018,
        content: '',
        tags: [
          ['e', encuesta.id, rt.url],
          ['response', 'qj518h583'],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, votoBeto))[2], isTrue);
    final votoCaro = Evento.crear(caro,
        kind: 1018,
        content: '',
        tags: [
          ['e', encuesta.id],
          ['response', 'gga6cdnqj'],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cCaro, votoCaro))[2], isTrue);
    var r = await pedir(cLector, 'q1', {
      'kinds': [1018],
      '#e': [encuesta.id]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {votoBeto.id, votoCaro.id});
    print('respuestas por #e: ${r.eventos.length}');

    // 3) Multiplechoice: una respuesta con dos opciones.
    final multi = Evento.crear(ana,
        kind: 1068,
        content: '¿Qué toppings?',
        tags: [
          ['option', 'a1', 'Jamón'],
          ['option', 'b2', 'Queso'],
          ['option', 'c3', 'Ananá'],
          ['polltype', 'multiplechoice'],
        ],
        createdAt: ahora + 3);
    expect((await publicar(cAna, multi))[2], isTrue);
    final votoMulti = Evento.crear(beto,
        kind: 1018,
        content: '',
        tags: [
          ['e', multi.id],
          ['response', 'a1'],
          ['response', 'c3'],
        ],
        createdAt: ahora + 4);
    expect((await publicar(cBeto, votoMulti))[2], isTrue);

    // 4) Sin polltype: vale singlechoice, se acepta igual.
    final sinTipo = Evento.crear(ana,
        kind: 1068,
        content: '¿Mate amargo?',
        tags: [
          ['option', 'si', 'Sí'],
          ['option', 'no', 'No'],
        ],
        createdAt: ahora + 5);
    expect((await publicar(cAna, sinTipo))[2], isTrue);
    r = await pedir(cLector, 'q2', {
      'kinds': [1068],
      'authors': [ana.publica]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {encuesta.id, multi.id, sinTipo.id});
    print('encuestas guardadas: ${r.eventos.length}');

    // Rechazos: ninguno se guarda.
    final invalidas = <(String, int, String, List<List<String>>)>[
      (
        'sin pregunta',
        1068,
        '',
        [
          ['option', 'a1', 'A'],
          ['option', 'b2', 'B'],
        ]
      ),
      (
        'una sola opción',
        1068,
        '¿?',
        [
          ['option', 'a1', 'A'],
        ]
      ),
      (
        'opción sin etiqueta',
        1068,
        '¿?',
        [
          ['option', 'a1'],
          ['option', 'b2', 'B'],
        ]
      ),
      (
        'id de opción no alfanumérico',
        1068,
        '¿?',
        [
          ['option', 'a-1', 'A'],
          ['option', 'b2', 'B'],
        ]
      ),
      (
        'id de opción repetido',
        1068,
        '¿?',
        [
          ['option', 'a1', 'A'],
          ['option', 'a1', 'Otra'],
        ]
      ),
      (
        'relay no ws',
        1068,
        '¿?',
        [
          ['option', 'a1', 'A'],
          ['option', 'b2', 'B'],
          ['relay', 'https://example.com'],
        ]
      ),
      (
        'polltype roto',
        1068,
        '¿?',
        [
          ['option', 'a1', 'A'],
          ['option', 'b2', 'B'],
          ['polltype', 'ranked'],
        ]
      ),
      (
        'polltype duplicado',
        1068,
        '¿?',
        [
          ['option', 'a1', 'A'],
          ['option', 'b2', 'B'],
          ['polltype', 'singlechoice'],
          ['polltype', 'multiplechoice'],
        ]
      ),
      (
        'endsAt no numérico',
        1068,
        '¿?',
        [
          ['option', 'a1', 'A'],
          ['option', 'b2', 'B'],
          ['endsAt', 'mañana'],
        ]
      ),
      (
        'endsAt ya pasado',
        1068,
        '¿?',
        [
          ['option', 'a1', 'A'],
          ['option', 'b2', 'B'],
          ['endsAt', '$ahora'],
        ]
      ),
      (
        'respuesta sin e',
        1018,
        '',
        [
          ['response', 'a1'],
        ]
      ),
      (
        'respuesta con dos e',
        1018,
        '',
        [
          ['e', encuesta.id],
          ['e', multi.id],
          ['response', 'a1'],
        ]
      ),
      (
        'respuesta e roto',
        1018,
        '',
        [
          ['e', 'xyz'],
          ['response', 'a1'],
        ]
      ),
      (
        'respuesta hint no ws',
        1018,
        '',
        [
          ['e', encuesta.id, 'https://example.com'],
          ['response', 'a1'],
        ]
      ),
      (
        'respuesta sin response',
        1018,
        '',
        [
          ['e', encuesta.id],
        ]
      ),
      (
        'response roto',
        1018,
        '',
        [
          ['e', encuesta.id],
          ['response', 'a-1'],
        ]
      ),
    ];
    for (var i = 0; i < invalidas.length; i++) {
      final (nombre, kind, content, tags) = invalidas[i];
      final ev = Evento.crear(ana,
          kind: kind, content: content, tags: tags, createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-88'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    // Lo válido sigue intacto tras los rechazos.
    r = await pedir(cLector, 'q3', {
      'kinds': [1068, 1018]
    });
    expect(r.eventos.map((e) => e['id']).toSet(), {
      encuesta.id,
      multi.id,
      sinTipo.id,
      votoBeto.id,
      votoCaro.id,
      votoMulti.id,
    });

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(88));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
