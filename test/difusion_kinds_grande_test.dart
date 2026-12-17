/// Difusión con lista de kinds grande (sesion.dart): la
/// unión de kinds sobre el tope del índice (64) no se
/// indexa bajo cada kind —un REQ válido trae 10 filtros x
/// 1.000 kinds y multiplicaba la referencia de la
/// suscripción por cada uno— y la sub queda como sin-kinds,
/// probada con coincide. Semántica intacta: muchos kinds
/// con el kind del evento recibe, sin él no, mixta
/// sin-kinds + muchos kinds recibe por el amplio, pocos
/// kinds sigue por el índice, reemplazar/CLOSE bajan la
/// suscripción (banco/bench_difusion_kinds_grande.py).

import 'package:ndart/claves.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('kinds grandes: entrega, mixta, pocos, reemplazo y close', () async {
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

    Future<List<String>> publicarYJuntar(int kind) async {
      final ev = Event.create(claves,
          kind: kind,
          content: 'nota ${n++}',
          tags: kind == 7
              ? [
                  ['e', 'a' * 64]
                ]
              : const []);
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

    // 10 filtros x 1.000 kinds ajenos al 1 (40000..49999).
    List<Map<String, dynamic>> grandes({bool conUno = false}) => [
          for (var i = 0; i < 10; i++)
            {
              'kinds': [
                if (conUno && i == 0) 1,
                for (var k = 40000 + i * 1000; k < 40000 + (i + 1) * 1000; k++)
                  if (!(conUno && i == 0 && k == 40000)) k,
              ],
              'limit': 0,
            },
        ];

    await suscribir('muchos-con-1', grandes(conUno: true));
    await suscribir('muchos-sin-1', grandes());
    await suscribir('mixta', [
      {'limit': 0},
      ...grandes().take(1),
    ]);
    await suscribir('pocos', [
      {
        'kinds': [1, 7],
        'limit': 0
      }
    ]);

    expect(await publicarYJuntar(1),
        unorderedEquals(['mixta', 'muchos-con-1', 'pocos']));
    expect(await publicarYJuntar(40005),
        unorderedEquals(['mixta', 'muchos-con-1', 'muchos-sin-1']));
    expect(await publicarYJuntar(7), unorderedEquals(['mixta', 'pocos']));

    // Reemplazar muchos-con-1 por kinds ajenos y cerrar
    // mixta: ninguno vuelve a recibir el kind 1.
    await suscribir('muchos-con-1', grandes());
    oyente.enviar(['CLOSE', 'mixta']);
    expect(await publicarYJuntar(1), ['pocos']);
  });
}
