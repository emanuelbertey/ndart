/// NIP-67: EOSE con pista finish/more/auth; auth exige AUTH antes.
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-67 finish y more', () async {
    final t = await levantar();
    final yo = ClavesNostr.generar();
    final cli = await t.conectar();
    for (var i = 0; i < 3; i++) {
      await publicar(cli, Evento.crear(yo, kind: 1, content: 'n$i'));
    }
    var r = await pedir(cli, 'a', {
      'kinds': [1]
    });
    expect(r.eventos, hasLength(3));
    expect(r.eose[2], ['finish']);
    r = await pedir(cli, 'b', {
      'kinds': [1],
      'limit': 2
    });
    expect(r.eventos, hasLength(2));
    expect(r.eose[2], contains('more'));
    expect((await t.info11())['supported_nips'], contains(67));
    await t.cerrar();
  });

  test('NIP-67 auth con AUTH antes del EOSE', () async {
    final t = await levantar();
    final ana = ClavesNostr.generar();
    final envoltorio = ClavesNostr.generar();
    final cli = await t.conectar();
    await publicar(
        cli,
        Evento.crear(envoltorio,
            kind: 1059,
            content:
                'AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
            tags: [
              ['p', ana.publica]
            ]));
    // Filtro amplio anónimo: no ve el 1059, EOSE trae auth y
    // el AUTH llegó antes (pedir lo salta, acá lo verificamos crudo).
    cli.enviar(['REQ', 's', <String, dynamic>{}]);
    final m1 = await cli.siguiente();
    expect(m1[0], 'AUTH');
    final m2 = await cli.siguiente();
    expect(m2[0], 'EOSE');
    expect(m2[2], contains('auth'));
    await t.cerrar();
  });

  test('NIP-67 kinds[1] con wraps guardados no pide AUTH', () async {
    // Regresión de velocidad: la pista auth se calculaba en todo
    // REQ anónimo juntando todos los destinatarios 1059; un
    // filtro que no puede matchear 1059 no debe dispararla.
    final t = await levantar();
    final ana = ClavesNostr.generar();
    final envoltorio = ClavesNostr.generar();
    final cli = await t.conectar();
    await publicar(
        cli,
        Evento.crear(envoltorio,
            kind: 1059,
            content:
                'AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
            tags: [
              ['p', ana.publica]
            ]));
    cli.enviar([
      'REQ',
      's',
      {
        'kinds': [1]
      }
    ]);
    final m = await cli.siguiente();
    expect(m[0], 'EOSE');
    expect(m[2], ['finish']);
    await t.cerrar();
  });
}
