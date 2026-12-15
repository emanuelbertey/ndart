/// Difusión indexada por id (sesion.dart): una suscripción
/// donde todos los filtros piden `ids` exactos solo es
/// candidata del evento con ese id, en vez de probarse en
/// cada evento como «sin kinds» (banco/bench_difusion_id.py).
/// Semántica intacta: id exacto y sin-kinds con id reciben,
/// id ajeno no, mixta id+amplio recibe por el amplio,
/// muchos ids (sobre el tope del índice) recibe por
/// kind/sin kinds, unión de dos filtros entrega cada id,
/// `ids: []` no recibe, reemplazar/CLOSE bajan la
/// suscripción del índice.

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('índice por id: entrega, mixta, muchos, unión, reemplazo y close',
      () async {
    final r = await levantar();
    addTearDown(r.cerrar);
    final oyente = await r.conectar();
    final pub = await r.conectar();
    final claves = ClavesNostr.generar();
    final ajeno = 'b' * 64;
    var n = 0;

    Future<void> suscribir(
        String subId, List<Map<String, dynamic>> filtros) async {
      oyente.enviar(['REQ', subId, ...filtros]);
      final m = await oyente.siguiente();
      expect(m[0], 'EOSE', reason: '$subId: $m');
      expect(m[1], subId);
    }

    Future<List<String>> publicarYJuntar(Evento ev) async {
      pub.enviar(['EVENT', ev.aJson()]);
      final ok = await pub.siguiente();
      expect(ok[0], 'OK');
      expect(ok[2], isTrue, reason: '$ok');
      final subs = <String>[];
      while (true) {
        final m =
            await oyente.siguienteConTimeout(const Duration(milliseconds: 700));
        if (m == null) return subs;
        expect(m[0], 'EVENT', reason: '$m');
        expect((m[2] as Map)['id'], ev.id);
        subs.add(m[1] as String);
      }
    }

    Evento nota() => Evento.crear(claves, kind: 1, content: 'nota ${n++}');
    // Eventos pre-creados: la sub por id necesita el id
    // antes de que el evento se publique.
    final ev1 = nota();
    final ev2 = nota();
    final ev3 = nota();
    final ev4 = nota();

    await suscribir('id', [
      {
        'kinds': [1],
        'ids': [ev1.id],
        'limit': 0
      }
    ]);
    await suscribir('ajeno', [
      {
        'ids': [ajeno],
        'limit': 0
      }
    ]);
    await suscribir('sin-kinds-id', [
      {
        'ids': [ev1.id],
        'limit': 0
      }
    ]);
    // Mixta: un filtro por id ajeno y otro amplio kinds[7]:
    // no todos piden ids, no es indexable por id; el kind 7
    // igual le llega.
    await suscribir('mixta', [
      {
        'ids': [ajeno],
        'limit': 0
      },
      {
        'kinds': [7],
        'limit': 0
      },
    ]);
    // Muchos ids (sobre el tope del índice): sigue por
    // kind/sin kinds.
    await suscribir('muchos', [
      {
        'ids': [
          ev1.id,
          for (var i = 1; i <= 40; i++) i.toRadixString(16).padLeft(64, '0')
        ],
        'limit': 0
      }
    ]);
    // Dos filtros con ids: indexable por la unión.
    await suscribir('union', [
      {
        'ids': [ev1.id],
        'limit': 0
      },
      {
        'ids': [ev2.id],
        'limit': 0
      },
    ]);
    await suscribir('vacia', [
      {'ids': <String>[], 'limit': 0}
    ]);
    await suscribir('reemplazo', [
      {
        'ids': [ev3.id],
        'limit': 0
      }
    ]);
    await suscribir('cierre', [
      {
        'ids': [ev4.id],
        'limit': 0
      }
    ]);

    expect(await publicarYJuntar(ev1),
        unorderedEquals(['id', 'muchos', 'sin-kinds-id', 'union']));
    expect(await publicarYJuntar(ev2), ['union']);
    // Kind 7 sin id pedido: solo mixta, por su filtro amplio.
    final reaccion = Evento.crear(claves, kind: 7, content: '+', tags: [
      ['e', 'a' * 64]
    ]);
    expect(await publicarYJuntar(reaccion), ['mixta']);

    // Reemplazar reemplazo por id ajeno y cerrar cierre:
    // ev3 y ev4 ya no le llegan a nadie.
    await suscribir('reemplazo', [
      {
        'ids': [ajeno],
        'limit': 0
      }
    ]);
    oyente.enviar(['CLOSE', 'cierre']);
    expect(await publicarYJuntar(ev3), isEmpty);
    expect(await publicarYJuntar(ev4), isEmpty);
  });
}
