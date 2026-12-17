/// Difusión indexada por autor (sesion.dart): una suscripción
/// donde todos los filtros piden `authors` exactos solo es
/// candidata de eventos de esos autores, en vez de probarse
/// en cada evento de su kind (banco/bench_difusion_autor.py).
/// Semántica intacta: autor exacto y sin-kinds con autor
/// reciben, autor ajeno no, mixta autor+amplio recibe por el
/// amplio, muchos autores (sobre el tope del índice) recibe
/// por kind, reemplazar/CLOSE bajan la suscripción del índice.

import 'package:ndart/claves.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('índice por autor: entrega, mixta, muchos, reemplazo y close', () async {
    final r = await levantar();
    addTearDown(r.cerrar);
    final oyente = await r.conectar();
    final pub = await r.conectar();
    final claves = ClavesNostr.generar();
    final autor = claves.publica;
    final ajeno = 'f' * 64;
    var n = 0;

    Future<void> suscribir(
        String subId, List<Map<String, dynamic>> filtros) async {
      oyente.enviar(['REQ', subId, ...filtros]);
      final m = await oyente.siguiente();
      expect(m[0], 'EOSE', reason: '$subId: $m');
      expect(m[1], subId);
    }

    Future<List<String>> publicarYJuntar(int kind) async {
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

    await suscribir('autor', [
      {
        'kinds': [1],
        'authors': [autor],
        'limit': 0
      }
    ]);
    await suscribir('ajeno', [
      {
        'kinds': [1],
        'authors': [ajeno],
        'limit': 0
      }
    ]);
    await suscribir('sin-kinds-autor', [
      {
        'authors': [autor],
        'limit': 0
      }
    ]);
    // Mixta: un filtro por autor ajeno y otro amplio kinds[7]:
    // no es indexable por autor, el kind 7 igual le llega.
    await suscribir('mixta', [
      {
        'authors': [ajeno],
        'limit': 0
      },
      {
        'kinds': [7],
        'limit': 0
      },
    ]);
    // Muchos autores (sobre el tope del índice): sigue por kind.
    await suscribir('muchos', [
      {
        'kinds': [1],
        'authors': [
          autor,
          for (var i = 1; i <= 40; i++) i.toRadixString(16).padLeft(64, '0'),
        ],
        'limit': 0
      }
    ]);

    expect(await publicarYJuntar(1),
        unorderedEquals(['autor', 'muchos', 'sin-kinds-autor']));
    expect(await publicarYJuntar(7),
        unorderedEquals(['mixta', 'sin-kinds-autor']));

    // Reemplazar autor por ajeno y cerrar sin-kinds-autor:
    // ninguno de los dos vuelve a recibir.
    await suscribir('autor', [
      {
        'kinds': [1],
        'authors': [ajeno],
        'limit': 0
      }
    ]);
    oyente.enviar(['CLOSE', 'sin-kinds-autor']);
    expect(await publicarYJuntar(1), ['muchos']);
  });
}
