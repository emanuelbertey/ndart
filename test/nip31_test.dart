/// Test NIP-31 por WebSocket: tag `alt` con resumen legible
/// en un kind custom desconocido para un cliente kind 1, en
/// vivo y por REQ tal cual se publicó; kind custom sin `alt`
/// entra igual (es SHOULD del cliente, no requisito del
/// relay, y la spec está marcada unrecommended); resumen
/// largo entra (corto es recomendación sin número). Rechazos
/// sin guardar: `alt` duplicado, sin valor, con tercer
/// elemento, vacío, solo espacios y con controles.
/// NIP-11 declara 31 (no 65/66).
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-31: resumen alt para kinds desconocidos', () async {
    final rt = await levantar();
    addTearDown(rt.cerrar);
    final ana = ClavesNostr.generar();
    final beto = ClavesNostr.generar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final cAna = await rt.conectar();
    final cBeto = await rt.conectar();
    final cLector = await rt.conectar();

    cLector.enviar([
      'REQ',
      'vivo',
      {
        'kinds': [7777]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // Kind custom con content no legible: el alt es el
    // fallback que un cliente kind 1 mostraría.
    final conAlt = Evento.crear(ana,
        kind: 7777,
        content: '{"jugada":"e4","tablero":"rnbqkbnr"}',
        tags: [
          ['alt', 'Partida de ajedrez: Ana jugó e4'],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, conAlt))[2], isTrue);
    var m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], conAlt.id);
    expect(m[2]['tags'],
        contains(equals(['alt', 'Partida de ajedrez: Ana jugó e4'])));

    // Sin alt entra igual: el relay no exige el resumen.
    final sinAlt = Evento.crear(beto,
        kind: 7777, content: '{"jugada":"e5"}', createdAt: ahora + 1);
    expect((await publicar(cBeto, sinAlt))[2], isTrue);
    m = await cLector.siguiente();
    expect(m[2]['id'], sinAlt.id);

    // Resumen largo: "corto" no tiene número en la spec.
    final largo = Evento.crear(ana,
        kind: 7777,
        content: '{}',
        tags: [
          ['alt', 'Resumen ${'muy ' * 100}largo'],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cAna, largo))[2], isTrue);
    m = await cLector.siguiente();
    expect(m[2]['id'], largo.id);
    cLector.enviar(['CLOSE', 'vivo']);
    print('en vivo: con alt, sin alt y alt largo');

    // Por REQ se sirven los tres, con el alt intacto.
    final r = await pedir(cLector, 'q1', {
      'kinds': [7777]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {conAlt.id, sinAlt.id, largo.id});
    final servido = r.eventos.firstWhere((e) => e['id'] == conAlt.id);
    expect(servido['tags'],
        contains(equals(['alt', 'Partida de ajedrez: Ana jugó e4'])));

    // Forma inválida: no entra ni se guarda.
    final invalidos = <(String, List<List<String>>)>[
      (
        'alt duplicado',
        [
          ['alt', 'uno'],
          ['alt', 'dos'],
        ]
      ),
      (
        'alt sin valor',
        [
          ['alt'],
        ]
      ),
      (
        'tercer elemento',
        [
          ['alt', 'resumen', 'extra'],
        ]
      ),
      (
        'alt vacío',
        [
          ['alt', ''],
        ]
      ),
      (
        'alt solo espacios',
        [
          ['alt', '   '],
        ]
      ),
      (
        'alt con control',
        [
          ['alt', 'resumen\tcon tab'],
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, tags) = invalidos[i];
      final ev = Evento.crear(ana,
          kind: 7777, content: '{}', tags: tags, createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-31'), reason: nombre);
    }

    final r2 = await pedir(cLector, 'q2', {
      'kinds': [7777]
    });
    expect(r2.eventos.map((e) => e['id']).toSet(),
        {conAlt.id, sinAlt.id, largo.id});
    print('rechazos sin guardar: ${invalidos.length}');

    final info = await rt.info11();
    print('NIP-11 supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(31));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
