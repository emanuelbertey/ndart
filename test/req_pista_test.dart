/// Pista `more` de NIP-67 sin COUNT(*) por REQ: sale de
/// pedir limite+1 filas por filtro (queryWithMore). El conteo
/// exacto solo queda para el solape entre filtros y limit: 0,
/// donde la fila extra no alcanza para decidir.
import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';
import 'cliente_ws.dart';

Future<({List<String> ids, List<dynamic> pista})> pedirVarios(
    ClienteWs c, String id, List<Map<String, dynamic>> filtros) async {
  c.enviar(['REQ', id, ...filtros]);
  final ids = <String>[];
  while (true) {
    final m = await c.siguiente();
    if (m[0] == 'AUTH') continue;
    if (m[0] == 'EOSE') {
      c.enviar(['CLOSE', id]);
      // EOSE completo: 2 elementos, sin pista (0c7ef95).
      return (ids: ids, pista: m.length > 2 ? m[2] as List<dynamic> : const []);
    }
    ids.add((m[2] as Map)['id'] as String);
  }
}

void main() {
  test('more por limite+1, completo sin pista, solape y limit 0', () async {
    final t = await levantar();
    final yo = NostrKeys.generate();
    final cli = await t.conectar();
    final eventos = <Event>[];
    for (var i = 0; i < 3; i++) {
      final e =
          Event.create(yo, kind: 1, content: 'n$i', createdAt: 1700000000 + i);
      eventos.add(e);
      await publicar(cli, e);
    }
    // limit 2 de 3: hay más, sin contar.
    var r = await pedirVarios(cli, 'a', [
      {
        'kinds': [1],
        'limit': 2
      }
    ]);
    expect(r.ids, hasLength(2));
    expect(r.pista, contains('more'));
    // Todo entra: EOSE completo, sin pista.
    r = await pedirVarios(cli, 'b', [
      {
        'kinds': [1],
        'limit': 3
      }
    ]);
    expect(r.ids, hasLength(3));
    expect(r.pista, isEmpty);
    // Solape: el +1 del primer filtro (el más viejo) ya viene
    // pedido por ids en el segundo; se mandó todo -> sin pista,
    // no un more falso.
    r = await pedirVarios(cli, 'c', [
      {
        'kinds': [1],
        'limit': 2
      },
      {
        'ids': [eventos.first.id]
      },
    ]);
    expect(r.ids.toSet(), hasLength(3));
    expect(r.pista, isEmpty);
    // limit: 0 no manda nada pero hay guardados -> more.
    r = await pedirVarios(cli, 'd', [
      {
        'kinds': [1],
        'limit': 0
      }
    ]);
    expect(r.ids, isEmpty);
    expect(r.pista, contains('more'));
    await t.close();
  });
}
