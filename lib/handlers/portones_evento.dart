/// Portones de entrada de un EVENT ya verificado: NIP-98,
/// PoW NIP-13, bans/allowlist NIP-86, vanish NIP-62,
/// protegido NIP-70 y dueño autenticado NIP-78/37. Si un
/// portón rechaza, manda el OK (y el desafío AUTH cuando
/// aplica) y devuelve false.
///
/// Entry gates for an already verified EVENT: NIP-98, PoW
/// NIP-13, bans/allowlist NIP-86, vanish NIP-62, protected
/// events NIP-70 and authenticated-owner checks NIP-78/37.
/// If a gate rejects the event, it sends the OK reply (and
/// the AUTH challenge when it applies) and returns false.
library;

import '../conexion_ws.dart';

import '../borrador.dart';
import '../datos_app.dart';
import '../evento.dart';
import '../pow.dart';
import '../protegido.dart';
import '../sesion.dart';

/// Runs every entry gate for [evento] on connection [ws] of
/// [sesion], in order: NIP-98 HTTP auth tokens (kind 27235)
/// are never accepted over WebSocket, NIP-13 proof of work
/// must meet the relay minimum, NIP-86 bans and allowlist
/// apply, a vanished pubkey (NIP-62) cannot publish again
/// up to its vanish timestamp, protected events (NIP-70,
/// including reposts embedding one), app data (NIP-78) and
/// drafts (NIP-37) require the connection to be
/// authenticated (NIP-42) as the author. Returns true when
/// the event may proceed; on rejection it sends the OK
/// reply (plus an AUTH challenge for the auth-required
/// gates) and returns false, storing nothing.
bool pasaPortonesEvento(Sesion sesion, ConexionWs ws, Evento evento) {
  // NIP-98: el token HTTP kind 27235 va en el header Authorization,
  // no se publica por WebSocket: difundirlo regalaría un token
  // válido (60 s) a cualquier suscripto para replay contra el RPC.
  if (evento.kind == 27235) {
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'invalid: kind 27235 es autorización HTTP (NIP-98), '
          'no se publica por WebSocket'
    ]);
    return false;
  }
  // NIP-13: si el relay exige PoW, sin dificultad (real y
  // comprometida en el tag nonce) no entra ni se difunde.
  final motivoPowEvento = motivoPow(evento, sesion.dificultadMinimaPow);
  if (motivoPowEvento != null) {
    sesion.enviar(ws, ['OK', evento.id, false, motivoPowEvento]);
    return false;
  }
  // NIP-86: bans de pubkey/evento/kind y allowlist si existe.
  // hayAlguno es existencia LIMIT 1: claves() cargaba la
  // allowlist entera en cada EVENT (ver gestion.dart).
  final g = sesion.gestion;
  if (g.tiene('banpubkey', evento.pubkey) ||
      g.tiene('banevent', evento.id) ||
      g.tiene('disallowkind', '${evento.kind}') ||
      (g.hayAlguno('allowpubkey') && !g.tiene('allowpubkey', evento.pubkey))) {
    // allowkind no es lista exclusiva: solo quita de disallowkind,
    // si no permitir un kind cerraría el relay a todos los demás.
    sesion.enviar(
        ws, ['OK', evento.id, false, 'blocked: gestión del relay (NIP-86)']);
    return false;
  }
  // NIP-62: lo desaparecido no resucita hasta el created_at del vanish.
  final vanishHasta = g.vanishHasta(evento.pubkey);
  if (evento.kind != 62 &&
      vanishHasta != null &&
      evento.createdAt <= vanishHasta) {
    sesion.enviar(
        ws, ['OK', evento.id, false, 'blocked: pubkey desaparecida (NIP-62)']);
    return false;
  }
  // NIP-70: un repost no puede embeber un evento protegido.
  if (repostEmbebeProtegido(evento)) {
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'invalid: repost con evento protegido embebido (NIP-70)'
    ]);
    return false;
  }
  // NIP-70: protegido (tag "-") solo entra si esta conexión está
  // autenticada (NIP-42) como el autor. Si no, desafío AUTH y
  // OK auth-required, como el flujo de ejemplo de la NIP.
  if (esProtegido(evento) &&
      !(sesion.autenticados[ws]?.contains(evento.pubkey) ?? false)) {
    sesion.emitirDesafio(ws);
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'auth-required: evento protegido, solo lo publica su autor '
          'autenticado (NIP-70)'
    ]);
    return false;
  }
  // NIP-78: datos de app 78/30078 solo los publica su dueño
  // autenticado (NIP-42); sin eso, desafío AUTH y OK
  // auth-required, y no se guarda nada.
  if (esDatosApp(evento.kind) &&
      !(sesion.autenticados[ws]?.contains(evento.pubkey) ?? false)) {
    sesion.emitirDesafio(ws);
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'auth-required: datos de app, solo los publica su dueño '
          'autenticado (NIP-78)'
    ]);
    return false;
  }
  // NIP-37: borrador 31234 / checkpoint 1234 / relays privados
  // 10013 solo los publica su autor autenticado (NIP-42), como
  // los datos de app; sin eso, desafío AUTH y no se guarda nada.
  if (esBorrador(evento.kind) &&
      !(sesion.autenticados[ws]?.contains(evento.pubkey) ?? false)) {
    sesion.emitirDesafio(ws);
    sesion.enviar(ws, [
      'OK',
      evento.id,
      false,
      'auth-required: borrador, solo lo publica su autor '
          'autenticado (NIP-37)'
    ]);
    return false;
  }
  return true;
}
