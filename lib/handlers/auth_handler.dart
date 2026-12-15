/// Handler del mensaje AUTH (NIP-42): valida el kind 22242
/// contra el desafío de la conexión y marca la pubkey como
/// autenticada en esa conexión. Responde OK como manda la NIP.
///
/// Lo barato (challenge/relay/vencimiento) va antes que la firma
/// y la firma Schnorr va al pool de isolates como en EVENT: un
/// AUTH falso no bloquea el hilo principal (banco/bench_auth.py:
/// 600 AUTH con challenge ajeno, ~1 s de isolate y 609-782 ms de
/// espera para un EOSE normal, antes de este orden).
library;

import '../conexion_ws.dart';

import '../autenticacion.dart';
import '../evento.dart';
import '../pool_verificacion.dart';
import '../sesion.dart';

/// ¿La conexión ya llegó al tope de pubkeys autenticadas y esta
/// sería una nueva? (ver limites.dart, maxAutenticadosPorConexion).
bool _sinCupo(Sesion sesion, ConexionWs ws, String pubkey) {
  final autenticados = sesion.autenticados[ws];
  return autenticados != null &&
      autenticados.length >= sesion.config.maxAutenticadosPorConexion &&
      !autenticados.contains(pubkey);
}

String _motivoSinCupo(Sesion sesion) =>
    'blocked: máximo ${sesion.config.maxAutenticadosPorConexion} pubkeys '
    'autenticadas por conexión';

void alAuth(Sesion sesion, ConexionWs ws, List<dynamic> mensaje) {
  final evento = mensaje.length >= 2 ? Evento.desdeJson(mensaje[1]) : null;
  if (evento == null) {
    sesion.enviar(ws, ['NOTICE', 'error: AUTH mal formado']);
    return;
  }
  final desafio = sesion.desafios[ws];
  final motivo = motivoAuthSinFirma(evento, desafio);
  if (motivo != null) {
    sesion.enviar(ws, ['OK', evento.id, false, motivo]);
    return;
  }
  // Tope de pubkeys por conexión, antes de pagar Schnorr: el
  // desafío se reusa y sin tope el conjunto crecía a 20/s para
  // siempre (ver limites.dart, banco/bench_auth_muchas.py).
  if (_sinCupo(sesion, ws, evento.pubkey)) {
    sesion.enviar(ws, ['OK', evento.id, false, _motivoSinCupo(sesion)]);
    return;
  }
  final firma =
      sesion.poolVerificacion.verificar(evento.pubkey, evento.id, evento.sig);
  if (firma == null) {
    // Backpressure: cola de verificación llena, como en EVENT.
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'rate-limited: cola de verificación llena, reintentá'
    ]);
    return;
  }
  firma.then((resultado) {
    if (resultado == ResultadoFirma.invalida) {
      sesion.enviar(
          ws, ['OK', evento.id, false, 'invalid: firma Schnorr no verifica']);
      return;
    }
    // Mientras verificaba, la conexión pudo cerrarse o pedir un
    // desafío nuevo: no autenticar contra un desafío viejo ni
    // recrear estado de una conexión ya olvidada.
    if (!sesion.clientes.containsKey(ws) || sesion.desafios[ws] != desafio) {
      sesion.enviar(ws, [
        'OK',
        evento.id,
        false,
        'auth-required: el desafío AUTH ya no es el de esta conexión'
      ]);
      return;
    }
    // Re-chequeo del tope: AUTH en ráfaga verifican en paralelo
    // y todos vieron cupo al entrar; el conjunto no pasa del
    // máximo aunque la ráfaga entera sea de claves nuevas.
    if (_sinCupo(sesion, ws, evento.pubkey)) {
      sesion.enviar(ws, ['OK', evento.id, false, _motivoSinCupo(sesion)]);
      return;
    }
    sesion.autenticados.putIfAbsent(ws, () => {}).add(evento.pubkey);
    sesion.enviar(ws, ['OK', evento.id, true, '']);
  });
}
