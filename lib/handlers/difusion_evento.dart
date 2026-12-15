/// Difusión en vivo de un evento aceptado a las
/// suscripciones candidatas por kind, con los portones por
/// conexión (destinatario autenticado en DM/gift wrap/
/// billetera/firma remota, dueño en datos de app/borradores
/// y grupo privado NIP-29).
///
/// Live broadcast of an accepted event to the candidate
/// subscriptions by kind, with the per-connection gates
/// (authenticated recipient for DM/gift wrap/wallet/remote
/// signing, owner for app data/drafts, and private NIP-29
/// group).
library;

import '../conexion_ws.dart';

import '../billetera.dart';
import '../borrador.dart';
import '../datos_app.dart';
import '../difusion.dart';
import '../evento.dart';
import '../firma_remota.dart';
import '../gift_wrap.dart';
import '../porton_grupo.dart';
import '../mensaje_directo.dart';
import '../sesion.dart';

/// Difunde [evento], ya aceptado, a las suscripciones candidatas
/// por kind/autor de [sesion] cuyos filtros coinciden, aplicando
/// una vez por conexión los portones de privacidad: gift wrap
/// NIP-17/59, firma remota NIP-46 y billetera NIP-47 solo al
/// destinatario autenticado, DM NIP-04 solo a autor o
/// destinatario autenticados, datos de app NIP-78 y borradores
/// NIP-37 solo a su dueño autenticado, y grupo privado/oculto
/// NIP-29 solo a miembros autenticados. El evento se codifica
/// una sola vez y por subId solo se antepone el prefijo.
///
/// Broadcasts [evento], already accepted, to the candidate
/// subscriptions by kind/author in [sesion] whose filters match,
/// applying the privacy gates once per connection: NIP-17/59
/// gift wrap, NIP-46 remote signing and NIP-47 wallet traffic
/// only to the authenticated recipient, NIP-04 DMs only to the
/// authenticated author or recipient, NIP-78 app data and NIP-37
/// drafts only to their authenticated owner, and private/hidden
/// NIP-29 groups only to authenticated members. The event is
/// encoded only once and per subId only the prefix is prepended.
void difundirEvento(Sesion sesion, Evento evento) {
  // NIP-17/59: destinatarios del gift wrap (1059 guardado y
  // 21059 efímero), una sola vez por evento (antes se rearmaba
  // la lista por cada cliente conectado).
  // NIP-17/59: gift wrap recipients (stored 1059 and ephemeral
  // 21059), computed once per event (the list used to be rebuilt
  // for every connected client).
  final destinatarios = esGiftWrap(evento.kind)
      ? destinatariosGiftWrap(evento)
      : const <String>[];
  // NIP-46: destinatario del 24133, una sola vez por evento.
  // NIP-46: recipient of the 24133, once per event.
  final destinatario46 =
      esFirmaRemota(evento.kind) ? destinatarioFirmaRemota(evento) : null;
  // NIP-47: destinatario del pedido/respuesta/notificación de
  // billetera, una sola vez por evento.
  // NIP-47: recipient of the wallet request/reply/notification,
  // once per event.
  final destinatario47 =
      esPrivadoBilletera(evento.kind) ? destinatarioBilletera(evento) : null;
  // NIP-04: destinatario del kind 4, una sola vez por evento.
  // NIP-04: recipient of the kind 4, once per event.
  final destinatario04 =
      esMensajeDirecto(evento.kind) ? destinatarioMensajeDirecto(evento) : null;
  // El evento se codifica una vez y por subId distinto solo se
  // concatena el prefijo (difusion.dart): antes cada subId
  // distinto pagaba el jsonEncode entero, y con 1.000 conexiones
  // cada una con su subId un evento de 2 KB costaba 31,4 ms de
  // hilo principal por difusión (0,8 ms con prefijo,
  // banco/bench_difusion_subids.dart).
  // The event is encoded once and per distinct subId only the
  // prefix is concatenated (difusion.dart): before, every distinct
  // subId paid the full jsonEncode, and with 1,000 connections each
  // with its own subId a 2 KB event cost 31.4 ms of main thread per
  // broadcast (0.8 ms with the prefix,
  // banco/bench_difusion_subids.dart).
  final textos = TextosEvento(evento);
  // NIP-29: el portón de grupo se resuelve una vez por evento
  // (tags + estado), no por cliente (ver portonGrupo en porton_grupo.dart).
  // NIP-29: the group gate is resolved once per event (tags plus
  // state), not per client (see portonGrupo in porton_grupo.dart).
  final porton = portonGrupo(sesion, evento);
  // Solo las suscripciones candidatas por kind/autor
  // (índices en sesion.dart): antes se probaba cada
  // suscripción viva contra cada evento, aunque pidiera
  // kinds o autores ajenos. Los
  // portones por conexión se resuelven una vez por conexión
  // candidata y se cachean para sus demás suscripciones.
  // Only the candidate subscriptions by kind/author (indexes in
  // sesion.dart): before, every live subscription was tested
  // against every event, even when it asked for unrelated kinds or
  // authors. The per-connection gates are resolved once per
  // candidate connection and cached for its other subscriptions.
  final pasaPortones = <ConexionWs, bool>{};
  bool pasa(ConexionWs ws) => pasaPortones.putIfAbsent(ws, () {
        final aut = sesion.autenticados[ws] ?? const <String>{};
        // NIP-17/59: el gift wrap en vivo (1059 y el efímero
        // 21059) solo va a su destinatario autenticado en esa
        // conexión.
        // NIP-17/59: live gift wrap (1059 and the ephemeral 21059)
        // only goes to its recipient authenticated on that
        // connection.
        if (esGiftWrap(evento.kind) && !destinatarios.any(aut.contains)) {
          return false;
        }
        // NIP-46: el pedido/respuesta de firma remota en vivo
        // solo va a su destinatario autenticado en esa conexión.
        // NIP-46: live remote-signing requests/replies only go to
        // their recipient authenticated on that connection.
        if (destinatario46 != null && !aut.contains(destinatario46)) {
          return false;
        }
        // NIP-47: el tráfico de billetera en vivo solo va a su
        // destinatario autenticado en esa conexión.
        // NIP-47: live wallet traffic only goes to its recipient
        // authenticated on that connection.
        if (destinatario47 != null && !aut.contains(destinatario47)) {
          return false;
        }
        // NIP-04: el DM legacy en vivo solo a su autor o a su
        // destinatario autenticados en esa conexión.
        // NIP-04: the live legacy DM only goes to its author or its
        // recipient authenticated on that connection.
        if (destinatario04 != null &&
            !aut.contains(destinatario04) &&
            !aut.contains(evento.pubkey)) {
          return false;
        }
        // NIP-78/37: datos de app y borradores en vivo solo a su
        // dueño autenticado en esa conexión.
        // NIP-78/37: live app data and drafts only go to their owner
        // authenticated on that connection.
        if ((esDatosApp(evento.kind) || esBorrador(evento.kind)) &&
            !aut.contains(evento.pubkey)) {
          return false;
        }
        // NIP-29: grupo privado/oculto en vivo solo a miembros
        // autenticados en esa conexión.
        // NIP-29: a live private/hidden group only goes to members
        // authenticated on that connection.
        return porton(aut);
      });
  for (final sub in sesion.candidatas(evento)) {
    if (!pasa(sub.ws)) continue;
    if (sub.filtros.any((f) => f.coincide(evento))) {
      sesion.enviarBytes(sub.ws, textos.para(sub.subId));
    }
  }
}
