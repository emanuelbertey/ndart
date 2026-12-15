/// Difusión indexada por tag (sesion.dart): una suscripción
/// donde todos los filtros comparten una letra de tag solo es
/// candidata de eventos que traen esa letra con un valor de
/// la unión, en vez de probarse en cada evento de su kind
/// (banco/bench_difusion_tag.py). Semántica intacta: tag
/// exacto y sin-kinds con tag reciben, tag ajeno no, mixta
/// tag+amplio recibe por el amplio, muchos valores (sobre el
/// tope del índice) recibe por kind, unión de dos filtros y
/// evento con los dos valores entrega una sola vez, `#t: []`
/// no recibe, reemplazar/CLOSE bajan la suscripción del índice.

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('índice por tag: entrega, mixta, muchos, unión, reemplazo y close',
      () async {
    final r = await levantar();
    addTearDown(r.cerrar);
    final oyente = await r.conectar();
    final pub = await r.conectar();
    final claves = ClavesNostr.generar();
    var n = 0;

    Future<void> suscribir(
        String subId, List<Map<String, dynamic>> filtros) async {
      oyente.enviar(['REQ', subId, ...filtros]);
      final m = await oyente.siguiente();
      expect(m[0], 'EOSE', reason: '$subId: $m');
      expect(m[1], subId);
    }

    Future<List<String>> publicarYJuntar(int kind,
        {List<List<String>>? tags}) async {
      final ev = Evento.crear(claves,
          kind: kind,
          content: 'nota ${n++}',
          tags: tags ??
              [
                ['e', 'a' * 64]
              ]);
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

    await suscribir('tag', [
      {
        'kinds': [1],
        '#t': ['nostr'],
        'limit': 0
      }
    ]);
    await suscribir('ajeno', [
      {
        'kinds': [1],
        '#t': ['ajeno'],
        'limit': 0
      }
    ]);
    await suscribir('sin-kinds-tag', [
      {
        '#t': ['nostr'],
        'limit': 0
      }
    ]);
    // Mixta: un filtro por tag ajeno y otro amplio kinds[7]:
    // no comparten letra, no es indexable por tag; el kind 7
    // igual le llega.
    await suscribir('mixta', [
      {
        '#t': ['ajeno'],
        'limit': 0
      },
      {
        'kinds': [7],
        'limit': 0
      },
    ]);
    // Muchos valores (sobre el tope del índice): sigue por kind.
    await suscribir('muchos', [
      {
        'kinds': [1],
        '#t': ['nostr', for (var i = 0; i < 40; i++) 'tema$i'],
        'limit': 0
      }
    ]);
    // Dos filtros con la misma letra: indexable por la unión.
    await suscribir('union', [
      {
        'kinds': [1],
        '#t': ['nostr'],
        'limit': 0
      },
      {
        'kinds': [1],
        '#t': ['bitcoin'],
        'limit': 0
      },
    ]);
    await suscribir('vacia', [
      {
        'kinds': [1],
        '#t': <String>[],
        'limit': 0
      }
    ]);

    expect(
        await publicarYJuntar(1, tags: [
          ['t', 'nostr']
        ]),
        unorderedEquals(['muchos', 'sin-kinds-tag', 'tag', 'union']));
    // Evento con los dos valores de la unión: union una vez.
    expect(
        await publicarYJuntar(1, tags: [
          ['t', 'nostr'],
          ['t', 'bitcoin']
        ]),
        unorderedEquals(['muchos', 'sin-kinds-tag', 'tag', 'union']));
    expect(
        await publicarYJuntar(1, tags: [
          ['t', 'otro']
        ]),
        isEmpty);
    expect(
        await publicarYJuntar(7, tags: [
          ['e', 'a' * 64],
          ['t', 'nostr']
        ]),
        unorderedEquals(['mixta', 'sin-kinds-tag']));

    // Reemplazar tag por ajeno y cerrar sin-kinds-tag.
    await suscribir('tag', [
      {
        'kinds': [1],
        '#t': ['ajeno'],
        'limit': 0
      }
    ]);
    oyente.enviar(['CLOSE', 'sin-kinds-tag']);
    expect(
        await publicarYJuntar(1, tags: [
          ['t', 'nostr']
        ]),
        unorderedEquals(['muchos', 'union']));
  });
}
