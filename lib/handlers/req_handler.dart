/// Handler del mensaje REQ: suscribe, responde EVENT... y EOSE.
///
/// Handler for the REQ message (NIP-01): registers the
/// subscription, replies with the stored matching EVENTs and
/// finishes with EOSE carrying the NIP-67 completeness hints.
/// Private kinds (direct messages, gift wraps, app data,
/// drafts, remote signing, wallet) require prior AUTH, and
/// private or hidden NIP-29 groups are not served to
/// non-members.
library;

import 'dart:convert';
import '../conexion_ws.dart';
import 'dart:math';
import 'dart:typed_data';

import '../acceso.dart';
import '../wallet.dart';
import '../draft.dart';
import '../app_data.dart';
import '../gift_wrap.dart';
import '../filter.dart';
import '../remote_signing.dart';
import '../grupos_ocultos.dart';
import '../limites.dart';
import '../direct_message.dart';
import '../sesion.dart';

/// Atiende un mensaje REQ de un cliente.
///
/// Handles one REQ message from a client.
///
/// [mensaje] is the decoded client message: a subscription id
/// string followed by one or more filter objects. A malformed
/// REQ is rejected with CLOSED (and any previous subscription
/// with the same id is dropped, since a new REQ replaces it);
/// a REQ without a subscription id gets a NOTICE instead. The
/// configured limits on filters per REQ, values per filter and
/// subscriptions per connection are enforced. Filters asking
/// for private kinds (4, 1059/21059, 78/30078, 31234/1234/
/// 10013, 24133, 23194-23197) without an authenticated identity
/// are rejected with an `auth-required:` CLOSED after emitting
/// an AUTH challenge. Stored matches are streamed in batches
/// with backpressure, abandoning the reply if the client
/// closes or replaces the subscription midway, and EOSE
/// carries the NIP-67 hints (`more`, `auth` or `finish`).
/// Asking for kind 28935 also yields one ephemeral NIP-43
/// invite signed by the relay, bounded per connection and
/// globally.
Future<void> alReq(Sesion sesion, ConexionWs ws, List<dynamic> mensaje) async {
  // NIP-01: CLOSED MUST al rechazar un REQ (con subId si vino);
  // y un REQ nuevo con el mismo id reemplaza al viejo, así que
  // si se rechaza la suscripción anterior también se baja.
  void rechazar(String subId, String motivo) {
    sesion.quitarSuscripcion(ws, subId);
    sesion.enviar(ws, ['CLOSED', ecoAcotado(subId), motivo]);
  }

  if (mensaje.length < 2 || mensaje[1] is! String) {
    sesion.enviar(ws, ['NOTICE', 'error: REQ sin subscription id']);
    return;
  }
  final subId = mensaje[1] as String;
  if (mensaje.length < 3 ||
      subId.isEmpty ||
      subId.length > 64 ||
      mensaje.sublist(2).any((f) => f is! Map)) {
    rechazar(subId, 'error: REQ inválido');
    return;
  }
  final crudos = mensaje.sublist(2);
  if (crudos.length > sesion.config.maxFiltros) {
    rechazar(
        subId, 'error: ${sesion.config.maxFiltros} filtros máximo por REQ');
    return;
  }
  for (final f in crudos) {
    final motivo =
        motivoFiltroInvalido(f as Map, sesion.config.maxValoresFiltro);
    if (motivo != null) {
      rechazar(subId, motivo);
      return;
    }
  }
  final subs = sesion.clientes[ws];
  if (subs != null &&
      !subs.containsKey(subId) &&
      subs.length >= sesion.config.maxSuscripciones) {
    rechazar(subId,
        'error: ${sesion.config.maxSuscripciones} suscripciones máximo por conexión');
    return;
  }
  // Sin copias del mismo filtro: cada una pagaría su SELECT y
  // quedaría retenida en la suscripción (ver filter.dart).
  final filtros = Filter.withoutDuplicates([
    for (final f in mensaje.sublist(2))
      Filter((f as Map).cast<String, dynamic>()),
  ]);
  // NIP-04/17/59/78/37/46/47 + 42: pedir DM legacy kind 4,
  // gift wrap 1059/21059, datos de
  // app 78/30078, borradores 31234/1234/10013 o firma remota
  // 24133 o billetera 23194/23195/23196/23197 sin autenticar exige AUTH primero (solo
  // destinatario/dueño).
  if (filtros.any((f) =>
          requestsGiftWrap(f.kinds) ||
          requestsDataApp(f.kinds) ||
          requestsDraft(f.kinds) ||
          requestsRemoteSigning(f.kinds) ||
          requestsWallet(f.kinds) ||
          requestsDirectMessage(f.kinds)) &&
      (sesion.autenticados[ws]?.isEmpty ?? true)) {
    sesion.emitirDesafio(ws);
    rechazar(
        subId,
        'auth-required: kind 4/1059/21059/78/30078/31234/1234/10013/24133/23194/23195/23196/23197 '
        'solo para su '
        'destinatario/dueño autenticado');
    return;
  }
  sesion.ponerSuscripcion(ws, subId, filtros);
  final autenticados = sesion.autenticados[ws] ?? const <String>{};
  // NIP-29: grupo privado/oculto no se sirve a no-miembros.
  final ocultos = gruposOcultos(sesion, autenticados);
  // Primero ids + tamaño (consultarIdsConMas): los textos JSON
  // armados por SQLite se traen por tandas al mandar, no se
  // materializa todo el resultado (un REQ limit=1000 de eventos
  // de 90 KB retenía ~90 MB mientras el cliente no leía, ver
  // banco/bench_req_memoria.py).
  final (:ids, :hayMas) = sesion.almacen.consultarIdsConMas(filtros,
      autenticados: autenticados,
      ocultarGrupos: ocultos.mensajes,
      ocultarMetadatosGrupos: ocultos.metadatos);
  // Prefijo en bytes una sola vez: los eventos vienen en bytes
  // UTF-8 de SQLite (bytesPorIds) y se arma prefijo+bytes+']'
  // sin materializar ni re-codificar el JSON de cada evento.
  final prefijo = utf8.encode('["EVENT",${jsonEncode(subId)},');
  // NIP-67: pista de completitud. more si quedó algo sin enviar
  // (tope propio o limit), auth si hay 1059 ocultos que podrían
  // verse autenticado, finish si se mandó todo. consultarConMas
  // lo sabe por la fila limite+1 sin contar todas las
  // coincidencias; el COUNT(*) exacto solo corre si hayMas es
  // null (solape entre filtros o limit: 0).
  final pistas = <String>[];
  if (hayMas ??
      sesion.almacen.contar(filtros,
              autenticados: autenticados,
              ocultarGrupos: ocultos.mensajes,
              ocultarMetadatosGrupos: ocultos.metadatos) >
          ids.length) {
    pistas.add('more');
  }
  // Solo si puede haber ocultos: algún filtro matchea 1059 (sin
  // kinds o con 1059) o hay grupos privados que ocultar. Un REQ
  // kinds[1] sin grupos privados no paga ni la existencia, y es
  // existencia LIMIT 1, no juntar destinatarios y recontar (ver
  // hayOcultosPorAuth: ~134 ms/REQ con 20.000 wraps).
  final puede1059 = filtros.any((f) =>
      f.kinds == null ||
      f.kinds!.contains(1059) ||
      requestsDirectMessage(f.kinds) ||
      requestsDataApp(f.kinds) ||
      requestsDraft(f.kinds));
  final puedeGrupo =
      ocultos.mensajes.isNotEmpty || ocultos.metadatos.isNotEmpty;
  final faltaAuth = autenticados.isEmpty &&
      (puede1059 || puedeGrupo) &&
      sesion.almacen.hayOcultosPorAuth(filtros,
          ocultarGrupos: ocultos.mensajes,
          ocultarMetadatosGrupos: ocultos.metadatos);
  if (faltaAuth) pistas.add('auth');
  if (pistas.isEmpty) pistas.add('finish');
  // Envío por tandas con backpressure (cola_salida.dart): un REQ
  // puede devolver 10 filtros x 1.000 eventos y encolarlo todo
  // de una haría parecer consumidor lento a un cliente que sí
  // lee. Cada tanda se trae de SQLite, se manda y espera a que
  // la cola drene antes de traer la siguiente: lo retenido es
  // una tanda + la cola acotada, no todo el resultado. La tanda
  // apunta a tope/8 bytes y se adapta según los bytes reales de
  // la anterior (sin pedir el tamaño en la consulta de ids, que
  // rompía el index-only): arranca con los ids que, aun siendo
  // todos eventos máximos, no pasan la tanda — con un tope de
  // cola chico, arrancar en 32 saturaba y cortaba al honesto
  // (test/limites_test.dart, REQ grande). Si mientras tanto el
  // cliente cierra o reemplaza la suscripción, se abandona.
  bool sigueViva() => identical(sesion.clientes[ws]?[subId], filtros);
  final tanda = sesion.topeColaSalida ~/ 8;
  var desde = 0;
  var cantidad = (tanda ~/ sesion.config.maxMensaje).clamp(1, 32);
  while (desde < ids.length) {
    final hasta = desde + cantidad > ids.length ? ids.length : desde + cantidad;
    final textos = sesion.almacen.bytesPorIds(ids.sublist(desde, hasta));
    var bytes = 0;
    for (var i = desde; i < hasta; i++) {
      final texto = textos[ids[i]];
      if (texto != null) {
        bytes += texto.length;
        sesion.enviarBytes(
            ws,
            (BytesBuilder(copy: false)
                  ..add(prefijo)
                  ..add(texto)
                  ..addByte(0x5D)) // ']'
                .takeBytes());
      }
    }
    desde = hasta;
    if (bytes > 0) {
      cantidad = (cantidad * tanda ~/ bytes).clamp(1, 1000);
    }
    if (desde < ids.length) {
      await sesion.esperarDrenaje(ws);
      if (!sigueViva()) return;
    }
  }
  if (!sigueViva()) return;
  // NIP-43: pedir 28935 genera una invitación efímera firmada
  // por el relay, solo para quien la pidió. Acotada (ver
  // limites.dart): una viva por conexión —repetir el REQ reusa
  // el mismo evento, sin fila en claims ni firma nuevas— y un
  // techo global de claims pendientes; sin identidad no se crea
  // el claim (antes quedaba la fila huérfana sin invitación).
  if (filtros.any((f) => f.kinds?.contains(28935) ?? false)) {
    final previa = sesion.invitaciones[ws];
    final claimPrevio = previa?.tags
        .where((t) => t.length >= 2 && t[0] == 'claim')
        .map((t) => t[1])
        .firstOrNull;
    if (previa != null &&
        claimPrevio != null &&
        sesion.gestion.claimValido(claimPrevio)) {
      sesion.enviar(ws, ['EVENT', subId, previa.toJson()]);
    } else if (sesion.identidad != null &&
        sesion.gestion.cantidadClaims() < sesion.topeClaimsPendientes) {
      final rnd = Random.secure();
      final claim = List.generate(
          16, (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      sesion.gestion.crearClaim(claim);
      final inv = invitacion(sesion, claim);
      if (inv != null) {
        sesion.invitaciones[ws] = inv;
        sesion.enviar(ws, ['EVENT', subId, inv.toJson()]);
      }
    } else if (sesion.identidad != null) {
      sesion.enviar(ws, [
        'NOTICE',
        'rate-limited: demasiadas invitaciones pendientes '
            '(máximo ${sesion.topeClaimsPendientes})'
      ]);
    }
  }
  if (faltaAuth) sesion.emitirDesafio(ws);
  sesion.enviar(ws, ['EOSE', subId, pistas]);
}
