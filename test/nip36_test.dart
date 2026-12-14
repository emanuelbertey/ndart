/// Test NIP-36 por WebSocket: tag `content-warning` con
/// motivo opcional en cualquier kind (nota del ejemplo de la
/// spec con `L`/`l` de NIP-32, nota sin motivo, artículo
/// 30023), en vivo y por REQ, filtrable por la calificación
/// `#L`/`#l`; nota sin aviso entra igual (el relay no esconde
/// nada, eso es del cliente). Rechazos sin guardar: aviso
/// duplicado, tercer elemento, motivo vacío o solo espacios.
/// NIP-11 declara 36 (no 65/66).
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-36: content-warning con motivo opcional', () async {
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
        'kinds': [1, 30023]
      }
    ]);
    expect((await cLector.siguiente())[0], 'EOSE');

    // Ejemplo de la spec: nota con t, calificación L/l
    // (namespace content-warning y otro) y aviso con motivo.
    final ejemplo = Evento.crear(ana,
        kind: 1,
        content: 'contenido sensible #hastag\n',
        tags: [
          ['t', 'hastag'],
          ['L', 'content-warning'],
          ['l', 'reason', 'content-warning'],
          ['L', 'social.nos.ontology'],
          ['l', 'NS-nud', 'social.nos.ontology'],
          ['content-warning', 'motivo de prueba'],
        ],
        createdAt: ahora);
    expect((await publicar(cAna, ejemplo))[2], isTrue);
    var m = await cLector.siguiente();
    expect(m[0], 'EVENT');
    expect(m[2]['id'], ejemplo.id);
    expect(m[2]['tags'],
        contains(equals(['content-warning', 'motivo de prueba'])));

    // Sin motivo también vale: el tag solo ya avisa.
    final sinMotivo = Evento.crear(beto,
        kind: 1,
        content: 'esto se esconde hasta aprobar',
        tags: [
          ['content-warning'],
        ],
        createdAt: ahora + 1);
    expect((await publicar(cBeto, sinMotivo))[2], isTrue);
    m = await cLector.siguiente();
    expect(m[2]['id'], sinMotivo.id);

    // En otro kind (artículo 30023) igual: no es solo kind 1.
    final articulo = Evento.crear(ana,
        kind: 30023,
        content: 'artículo con aviso',
        tags: [
          ['d', 'con-aviso'],
          ['title', 'Con aviso'],
          ['content-warning', 'spoilers del final'],
        ],
        createdAt: ahora + 2);
    expect((await publicar(cAna, articulo))[2], isTrue);
    m = await cLector.siguiente();
    expect(m[2]['id'], articulo.id);
    cLector.enviar(['CLOSE', 'vivo']);
    print('en vivo: ejemplo spec, sin motivo y artículo 30023');

    // Sin aviso entra igual y se sirve igual: esconder es del
    // cliente, el relay no filtra por content-warning.
    final comun = Evento.crear(beto,
        kind: 1, content: 'nota común', createdAt: ahora + 3);
    expect((await publicar(cBeto, comun))[2], isTrue);

    var r = await pedir(cLector, 'q1', {
      'kinds': [1, 30023]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {ejemplo.id, sinMotivo.id, articulo.id, comun.id});

    // La calificación L/l sí se filtra (NIP-32): por namespace
    // y por valor, solo cae el ejemplo de la spec.
    r = await pedir(cLector, 'q2', {
      'kinds': [1],
      '#L': ['content-warning']
    });
    expect(r.eventos.map((e) => e['id']), [ejemplo.id]);
    r = await pedir(cLector, 'q3', {
      'kinds': [1],
      '#l': ['reason']
    });
    expect(r.eventos.map((e) => e['id']), [ejemplo.id]);
    print('REQ kinds 1/30023: 4; por #L/#l solo el ejemplo');

    // Forma inválida: no entra ni se guarda.
    final invalidos = <(String, List<List<String>>)>[
      (
        'aviso duplicado',
        [
          ['content-warning', 'uno'],
          ['content-warning', 'dos'],
        ]
      ),
      (
        'aviso duplicado sin motivo',
        [
          ['content-warning'],
          ['content-warning'],
        ]
      ),
      (
        'tercer elemento',
        [
          ['content-warning', 'motivo', 'extra'],
        ]
      ),
      (
        'motivo vacío',
        [
          ['content-warning', ''],
        ]
      ),
      (
        'motivo solo espacios',
        [
          ['content-warning', '   '],
        ]
      ),
    ];
    for (var i = 0; i < invalidos.length; i++) {
      final (nombre, tags) = invalidos[i];
      final ev = Evento.crear(ana,
          kind: 1,
          content: 'aviso roto',
          tags: tags,
          createdAt: ahora + 10 + i);
      final ok = await publicar(cAna, ev);
      expect(ok[2], isFalse, reason: nombre);
      expect(ok[3], contains('NIP-36'), reason: nombre);
      print('rechazo $nombre: ${ok[3]}');
    }

    r = await pedir(cLector, 'q4', {
      'kinds': [1, 30023]
    });
    expect(r.eventos.map((e) => e['id']).toSet(),
        {ejemplo.id, sinMotivo.id, articulo.id, comun.id});
    print('guardados solo los 4 válidos');

    final info = await rt.info11();
    print('supported_nips: ${info['supported_nips']}');
    expect(info['supported_nips'], contains(36));
    expect(info['supported_nips'], contains(65));
    expect(info['supported_nips'], contains(66));
  });
}
