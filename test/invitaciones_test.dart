/// Tope de acuñación de invitaciones NIP-43 (28935): una viva
/// por conexión y techo global de claims pendientes. Antes cada
/// REQ anónimo creaba una fila en claims y firmaba en el hilo
/// principal (banco/bench_invitaciones.py: 500 claims distintos
/// en 0,83 s con 20 conexiones).
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';
import 'cliente_ws.dart';

/// REQ kinds[28935]: devuelve (claim, avisos) hasta EOSE.
Future<(String?, List<String>)> pedirInvitacion(ClienteWs c, String id) async {
  c.enviar([
    'REQ',
    id,
    {
      'kinds': [28935]
    }
  ]);
  String? claim;
  final avisos = <String>[];
  while (true) {
    final m = await c.siguiente();
    if (m[0] == 'EVENT') {
      final tags = ((m[2] as Map)['tags'] as List).cast<List>();
      claim = tags.firstWhere((t) => t[0] == 'claim')[1] as String;
    } else if (m[0] == 'NOTICE') {
      avisos.add(m[1] as String);
    } else if (m[0] == 'EOSE') {
      c.enviar(['CLOSE', id]);
      return (claim, avisos);
    }
  }
}

void main() {
  test('invitación 28935: reuso por conexión y techo global', () async {
    final t = await levantar(topeClaimsPendientes: 2);
    final gestion = t.relay.sesion.gestion;

    // Repetir el REQ en la misma conexión reusa el mismo claim:
    // una sola fila en claims.
    final a = await t.conectar();
    final (claimA, _) = await pedirInvitacion(a, 'i1');
    expect(claimA, isNotNull);
    for (var i = 2; i <= 3; i++) {
      final (otra, _) = await pedirInvitacion(a, 'i$i');
      expect(otra, claimA);
    }
    expect(gestion.cantidadClaims(), 1);

    // Otra conexión acuña la suya; con eso se llega al techo (2).
    final b = await t.conectar();
    final (claimB, _) = await pedirInvitacion(b, 'i1');
    expect(claimB, isNotNull);
    expect(claimB, isNot(claimA));
    expect(gestion.cantidadClaims(), 2);

    // Una tercera ya no acuña: NOTICE rate-limited, sin fila nueva.
    final c = await t.conectar();
    final (claimC, avisos) = await pedirInvitacion(c, 'i1');
    expect(claimC, isNull);
    expect(avisos.single, startsWith('rate-limited:'));
    expect(gestion.cantidadClaims(), 2);

    // Al usarse un claim en un join, la misma conexión puede
    // acuñar una invitación nueva (la previa ya no es válida).
    final yo = ClavesNostr.generar();
    await autenticar(a, yo); // el 28934 lleva tag `-` (NIP-70)
    final ok = await publicar(
        a,
        Evento.crear(yo, kind: 28934, content: '', tags: [
          ['-'],
          ['claim', claimA!],
        ]));
    expect(ok[2], isTrue, reason: '$ok');
    expect(gestion.cantidadClaims(), 1);
    final (claimA2, _) = await pedirInvitacion(a, 'i4');
    expect(claimA2, isNotNull);
    expect(claimA2, isNot(claimA));
    expect(gestion.cantidadClaims(), 2);

    await t.cerrar();
  });
}
