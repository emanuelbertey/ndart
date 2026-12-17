/// Difusión indexada por kind (sesion.dart): la difusión solo
/// prueba las suscripciones candidatas del kind del evento más
/// las sin `kinds`, en vez de todas las vivas
/// (banco/bench_difusion_kinds.py). Semántica intacta: comodín
/// recibe, mixta (con y sin kinds) recibe una sola vez,
/// `kinds: []` no recibe, reemplazar/CLOSE/REQ rechazado bajan
/// la suscripción del índice.

import 'package:ndart/claves.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('índice por kind: entrega, reemplazo, close y rechazo', () async {
    final r = await levantar();
    addTearDown(r.cerrar);
    final oyente = await r.conectar();
    final pub = await r.conectar();
    final claves = ClavesNostr.generar();
    var n = 0;

    Future<void> suscribir(String subId, List<Map<String, dynamic>> filtros,
        {bool rechazado = false}) async {
      oyente.enviar(['REQ', subId, ...filtros]);
      final m = await oyente.siguiente();
      expect(m[0], rechazado ? 'CLOSED' : 'EOSE', reason: '$subId: $m');
      expect(m[1], subId);
    }

    /// Publica un evento y junta los EVENT en vivo del oyente
    /// hasta que se calla 700 ms: devuelve los subIds.
    Future<List<String>> publicarYJuntar(int kind) async {
      // Tag e: el kind 7 (reacción NIP-25) lo exige.
      final ev =
          Event.create(claves, kind: kind, content: 'nota ${n++}', tags: [
        ['e', 'a' * 64]
      ]);
      pub.enviar(['EVENT', ev.toJson()]);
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

    await suscribir('ajena', [
      {
        'kinds': [7],
        'limit': 0
      }
    ]);
    await suscribir('comodin', [
      {'limit': 0}
    ]);
    await suscribir('mixta', [
      {
        'kinds': [7],
        'limit': 0
      },
      {'limit': 0},
    ]);
    await suscribir('vacia', [
      {'kinds': <int>[], 'limit': 0}
    ]);

    // Kind 1: comodín y mixta (por su filtro sin kinds), una
    // vez cada una; ajena y vacía no.
    expect(await publicarYJuntar(1), unorderedEquals(['comodin', 'mixta']));
    // Kind 7: ajena, comodín y mixta — mixta está indexada en
    // ambos conjuntos y no se duplica.
    expect(await publicarYJuntar(7),
        unorderedEquals(['ajena', 'comodin', 'mixta']));

    // Reemplazar comodin por kinds[7]: el kind 1 ya no le llega.
    await suscribir('comodin', [
      {
        'kinds': [7],
        'limit': 0
      }
    ]);
    expect(await publicarYJuntar(1), ['mixta']);

    // CLOSE baja mixta del índice.
    oyente.enviar(['CLOSE', 'mixta']);
    expect(await publicarYJuntar(1), isEmpty);
    expect(await publicarYJuntar(7), unorderedEquals(['ajena', 'comodin']));

    // Un REQ rechazado con el mismo subId también baja la sub.
    await suscribir(
        'ajena',
        [
          {'kinds': 'no-es-lista'}
        ],
        rechazado: true);
    expect(await publicarYJuntar(7), ['comodin']);
  });
}
