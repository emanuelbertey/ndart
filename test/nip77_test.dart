/// NIP-77 por WS: NEG-OPEN/NEG-MSG reconcilia have/need reales,
/// NEG-ERR en filtro inválido y 1059 sin auth, NEG-CLOSE libera.
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/negentropy.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  test('NIP-77 reconciliación have/need contra el relay', () async {
    final t = await levantar();
    final yo = ClavesNostr.generar();
    final cli = await t.conectar();
    final ahora = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final enRelay = <Evento>[];
    for (var i = 0; i < 30; i++) {
      final e = Evento.crear(yo,
          kind: 1, content: 'relay $i', createdAt: ahora - 1000 + i * 10);
      enRelay.add(e);
      expect((await publicar(cli, e))[2], isTrue);
    }
    // Cliente: tiene 20 de esos + 5 que el relay no tiene.
    final soloCliente = [
      for (var i = 0; i < 5; i++)
        Evento.crear(yo,
            kind: 1, content: 'cliente $i', createdAt: ahora - 500 + i * 10)
    ];
    final mios = [...enRelay.take(20), ...soloCliente];
    final neg = Negentropy(
        [for (final e in mios) RegistroNegentropy.hex(e.createdAt, e.id)]);
    cli.enviar([
      'NEG-OPEN',
      'sync1',
      {'kinds': [1]},
      bytesAHex(neg.initiate())
    ]);
    final have = <String>{};
    final need = <String>{};
    var rondas = 0;
    while (rondas++ < 20) {
      final m = await cli.siguiente();
      expect(m[0], 'NEG-MSG', reason: '$m');
      final r = neg.reconcile(hexABytes(m[2] as String));
      have.addAll(r.have.map(bytesAHex));
      need.addAll(r.need.map(bytesAHex));
      if (r.respuesta == null) break;
      cli.enviar(['NEG-MSG', 'sync1', bytesAHex(r.respuesta!)]);
      // Respuesta todo-Skip = rangos resueltos: el relay no
      // contesta nada más, no hay que esperarlo.
      if (Negentropy([]).reconcile(r.respuesta!).respuesta == null) break;
    }
    expect(have, soloCliente.map((e) => e.id).toSet());
    expect(need, enRelay.skip(20).map((e) => e.id).toSet());
    cli.enviar(['NEG-CLOSE', 'sync1']);
    // Tras CLOSE, NEG-MSG da NEG-ERR closed.
    cli.enviar(['NEG-MSG', 'sync1', '61']);
    var m = await cli.siguiente();
    expect(m[0], 'NEG-ERR');
    expect(m[2] as String, startsWith('closed:'));

    // Filtro inválido y 1059 sin auth: NEG-ERR.
    cli.enviar([
      'NEG-OPEN',
      'malo',
      {'kinds': ['x']},
      '61'
    ]);
    m = await cli.siguiente();
    expect(m[0], 'NEG-ERR');
    cli.enviar([
      'NEG-OPEN',
      'dm',
      {'kinds': [1059]},
      '61'
    ]);
    m = await cli.siguiente();
    expect(m[0], 'AUTH');
    m = await cli.siguiente();
    expect(m[0], 'NEG-ERR');
    expect(m[2] as String, startsWith('auth-required:'));
    await t.cerrar();
  });
}
