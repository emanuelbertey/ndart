/// Handler del mensaje AUTH (NIP-42): valida el kind 22242
/// contra el desafío de la conexión y marca la pubkey como
/// autenticada en esa conexión. Responde OK como manda la NIP.
///
/// Lo barato (challenge/relay/vencimiento) va antes que la firma
/// y la firma Schnorr va al pool de isolates como en EVENT: un
/// AUTH falso no bloquea el hilo principal (banco/bench_auth.py:
/// 600 AUTH con challenge ajeno, ~1 s de isolate y 609-782 ms de
/// espera para un EOSE normal, antes de este orden).
///
/// Handler for the AUTH message (NIP-42): validates the kind
/// 22242 event against the connection challenge and marks the
/// pubkey as authenticated on that connection. It replies with
/// OK, as the NIP requires.
///
/// The cheap checks (challenge, relay, freshness) run before the
/// signature, and the Schnorr signature goes to the isolate pool
/// just like EVENT: a forged AUTH never blocks the main thread.
library;

import '../conexion_ws.dart';

import '../authentication.dart';
import '../event.dart';
import '../pool_verificacion.dart';
import '../sesion.dart';

/// ¿La conexión ya llegó al tope de pubkeys autenticadas y esta
/// sería una nueva? (ver limites.dart, maxAuthenticatedPerConnection).
///
/// Has this connection already reached the cap of authenticated
/// pubkeys, and would this one be a new entry? (See limites.dart,
/// maxAuthenticatedPerConnection.)
bool _sinCupo(Sesion sesion, ConexionWs ws, String pubkey) {
  final autenticados = sesion.autenticados[ws];
  return autenticados != null &&
      autenticados.length >= sesion.config.maxAuthenticatedPerConnection &&
      !autenticados.contains(pubkey);
}

String _motivoSinCupo(Sesion sesion) =>
    'blocked: máximo ${sesion.config.maxAuthenticatedPerConnection} pubkeys '
    'autenticadas por conexión';

/// Atiende un mensaje AUTH de un cliente.
///
/// Handles one AUTH message from a client.
///
/// [mensaje] is the decoded client message, whose second element
/// must be the signed kind 22242 event. A malformed message gets
/// a NOTICE; every other outcome gets an OK reply carrying the
/// event id, a boolean, and a reason string on rejection. On
/// success the event pubkey is recorded as authenticated on [ws]
/// in [sesion].
///
/// Validation order: cheap checks first (kind, challenge, relay,
/// freshness, per-connection pubkey cap), then the Schnorr
/// signature on the verification pool. If that queue is full the
/// reply is rate-limited instead of blocking. When the signature
/// result arrives, the connection and its challenge are checked
/// again, so a connection that closed or asked for a fresh
/// challenge in the meantime is never authenticated against the
/// old one, and the pubkey cap is re-checked so a parallel burst
/// of AUTH messages cannot exceed it.
void alAuth(Sesion sesion, ConexionWs ws, List<dynamic> mensaje) {
  final evento = mensaje.length >= 2 ? Event.fromJson(mensaje[1]) : null;
  if (evento == null) {
    sesion.enviar(ws, ['NOTICE', 'error: AUTH mal formado']);
    return;
  }
  final desafio = sesion.desafios[ws];
  final motivo = authReasonWithoutSignature(evento, desafio);
  if (motivo != null) {
    sesion.enviar(ws, ['OK', evento.id, false, motivo]);
    return;
  }
  // Tope de pubkeys por conexión, antes de pagar Schnorr: el
  // desafío se reusa y sin tope el conjunto crecía a 20/s para
  // siempre (ver limites.dart, banco/bench_auth_muchas.py).
  // Per-connection pubkey cap, before paying for Schnorr: the
  // challenge is reused, and without a cap the set grew at
  // 20 per second forever (see limites.dart).
  if (_sinCupo(sesion, ws, evento.pubkey)) {
    sesion.enviar(ws, ['OK', evento.id, false, _motivoSinCupo(sesion)]);
    return;
  }
  // Mismo cache id+sig que EVENT (ver event_handler.dart):
  // authReasonWithoutSignature ya probó que el id es el hash de los
  // campos, así que repetir el mismo AUTH —válido o con firma
  // basura— no vuelve a pagar Schnorr en el pool.
  // Same id+sig cache as EVENT (see event_handler.dart):
  // authReasonWithoutSignature already proved the id is the hash of
  // the fields, so repeating the same AUTH, valid or with a
  // garbage signature, does not pay Schnorr in the pool again.
  final firmaCache = Event.signatureInCache(evento.id, evento.sig);
  if (firmaCache == false) {
    sesion.enviar(
        ws, ['OK', evento.id, false, 'invalid: firma Schnorr no verifica']);
    return;
  }
  final Future<ResultadoFirma>? firma;
  if (firmaCache == true) {
    firma = Future.value(ResultadoFirma.valida);
  } else {
    firma = sesion.poolVerificacion
        .verificar(evento.pubkey, evento.id, evento.sig)
        ?.then((resultado) {
      Event.storeSignatureInCache(
          evento.id, evento.sig, resultado == ResultadoFirma.valida);
      return resultado;
    });
  }
  if (firma == null) {
    // Backpressure: cola de verificación llena, como en EVENT.
    // Backpressure: verification queue full, just like EVENT.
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
    // While verification ran, the connection may have closed or
    // asked for a new challenge: never authenticate against an
    // old challenge, nor recreate state for a forgotten
    // connection.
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
    // Re-check the cap: a burst of AUTH messages verifies in
    // parallel and each one saw room on entry; the set never
    // exceeds the maximum even if the whole burst is new keys.
    if (_sinCupo(sesion, ws, evento.pubkey)) {
      sesion.enviar(ws, ['OK', evento.id, false, _motivoSinCupo(sesion)]);
      return;
    }
    sesion.autenticados.putIfAbsent(ws, () => {}).add(evento.pubkey);
    sesion.enviar(ws, ['OK', evento.id, true, '']);
  });
}
