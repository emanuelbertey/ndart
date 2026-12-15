/// Difusión en vivo de un evento aceptado a las
/// suscripciones candidatas por kind, con los portones por
/// conexión (destinatario autenticado en DM/gift wrap/
/// billetera/firma remota, dueño en datos de app/borradores
/// y grupo privado NIP-29).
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

void difundirEvento(Sesion sesion, Evento evento) {
  // NIP-17/59: destinatarios del gift wrap (1059 guardado y
  // 21059 efímero), una sola vez por evento (antes se rearmaba
  // la lista por cada cliente conectado).
  final destinatarios = esGiftWrap(evento.kind)
      ? destinatariosGiftWrap(evento)
      : const <String>[];
  // NIP-46: destinatario del 24133, una sola vez por evento.
  final destinatario46 =
      esFirmaRemota(evento.kind) ? destinatarioFirmaRemota(evento) : null;
  // NIP-47: destinatario del pedido/respuesta/notificación de
  // billetera, una sola vez por evento.
  final destinatario47 =
      esPrivadoBilletera(evento.kind) ? destinatarioBilletera(evento) : null;
  // NIP-04: destinatario del kind 4, una sola vez por evento.
  final destinatario04 =
      esMensajeDirecto(evento.kind) ? destinatarioMensajeDirecto(evento) : null;
  // El evento se codifica una vez y por subId distinto solo se
  // concatena el prefijo (difusion.dart): antes cada subId
  // distinto pagaba el jsonEncode entero, y con 1.000 conexiones
  // cada una con su subId un evento de 2 KB costaba 31,4 ms de
  // hilo principal por difusión (0,8 ms con prefijo,
  // banco/bench_difusion_subids.dart).
  final textos = TextosEvento(evento);
  // NIP-29: el portón de grupo se resuelve una vez por evento
  // (tags + estado), no por cliente (ver portonGrupo en porton_grupo.dart).
  final porton = portonGrupo(sesion, evento);
  // Solo las suscripciones candidatas por kind/autor
  // (índices en sesion.dart): antes se probaba cada
  // suscripción viva contra cada evento, aunque pidiera
  // kinds o autores ajenos. Los
  // portones por conexión se resuelven una vez por conexión
  // candidata y se cachean para sus demás suscripciones.
  final pasaPortones = <ConexionWs, bool>{};
  bool pasa(ConexionWs ws) => pasaPortones.putIfAbsent(ws, () {
        final aut = sesion.autenticados[ws] ?? const <String>{};
        // NIP-17/59: el gift wrap en vivo (1059 y el efímero
        // 21059) solo va a su destinatario autenticado en esa
        // conexión.
        if (esGiftWrap(evento.kind) && !destinatarios.any(aut.contains)) {
          return false;
        }
        // NIP-46: el pedido/respuesta de firma remota en vivo
        // solo va a su destinatario autenticado en esa conexión.
        if (destinatario46 != null && !aut.contains(destinatario46)) {
          return false;
        }
        // NIP-47: el tráfico de billetera en vivo solo va a su
        // destinatario autenticado en esa conexión.
        if (destinatario47 != null && !aut.contains(destinatario47)) {
          return false;
        }
        // NIP-04: el DM legacy en vivo solo a su autor o a su
        // destinatario autenticados en esa conexión.
        if (destinatario04 != null &&
            !aut.contains(destinatario04) &&
            !aut.contains(evento.pubkey)) {
          return false;
        }
        // NIP-78/37: datos de app y borradores en vivo solo a su
        // dueño autenticado en esa conexión.
        if ((esDatosApp(evento.kind) || esBorrador(evento.kind)) &&
            !aut.contains(evento.pubkey)) {
          return false;
        }
        // NIP-29: grupo privado/oculto en vivo solo a miembros
        // autenticados en esa conexión.
        return porton(aut);
      });
  for (final sub in sesion.candidatas(evento)) {
    if (!pasa(sub.ws)) continue;
    if (sub.filtros.any((f) => f.coincide(evento))) {
      final (texto, bytes) = textos.para(sub.subId);
      sesion.enviarTexto(sub.ws, texto, bytesUtf8: bytes);
    }
  }
}
