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

import '../access.dart';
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

/// Handles one REQ message from a client.
///
/// [message] is the decoded client message: a subscription id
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
Future<void> handleReq(
    Sesion session, ConexionWs ws, List<dynamic> message) async {
  // NIP-01: CLOSED is a MUST when rejecting a REQ (with the
  // subId when given); and a new REQ with the same id replaces
  // the old one, so on rejection the previous subscription is
  // dropped too.
  void reject(String subId, String reason) {
    session.quitarSuscripcion(ws, subId);
    session.enviar(ws, ['CLOSED', ecoAcotado(subId), reason]);
  }

  if (message.length < 2 || message[1] is! String) {
    session.enviar(ws, ['NOTICE', 'error: REQ sin subscription id']);
    return;
  }
  final subId = message[1] as String;
  if (message.length < 3 ||
      subId.isEmpty ||
      subId.length > 64 ||
      message.sublist(2).any((f) => f is! Map)) {
    reject(subId, 'error: REQ inválido');
    return;
  }
  final rawFilters = message.sublist(2);
  if (rawFilters.length > session.config.maxFilters) {
    reject(subId, 'error: ${session.config.maxFilters} filtros máximo por REQ');
    return;
  }
  for (final f in rawFilters) {
    final reason =
        motivoFiltroInvalido(f as Map, session.config.maxFilterValues);
    if (reason != null) {
      reject(subId, reason);
      return;
    }
  }
  final subs = session.clientes[ws];
  if (subs != null &&
      !subs.containsKey(subId) &&
      subs.length >= session.config.maxSubscriptions) {
    reject(subId,
        'error: ${session.config.maxSubscriptions} suscripciones máximo por conexión');
    return;
  }
  // No copies of the same filter: each one would pay its own
  // SELECT and stay retained in the subscription (see
  // filter.dart).
  final filters = Filter.withoutDuplicates([
    for (final f in message.sublist(2))
      Filter((f as Map).cast<String, dynamic>()),
  ]);
  // NIP-04/17/59/78/37/46/47 + 42: asking for legacy DMs
  // (kind 4), gift wraps (1059/21059), app data (78/30078),
  // drafts (31234/1234/10013), remote signing (24133) or wallet
  // events (23194/23195/23196/23197) unauthenticated requires
  // AUTH first (recipient/owner only).
  if (filters.any((f) =>
          requestsGiftWrap(f.kinds) ||
          requestsDataApp(f.kinds) ||
          requestsDraft(f.kinds) ||
          requestsRemoteSigning(f.kinds) ||
          requestsWallet(f.kinds) ||
          requestsDirectMessage(f.kinds)) &&
      (session.autenticados[ws]?.isEmpty ?? true)) {
    session.emitirDesafio(ws);
    reject(
        subId,
        'auth-required: kind 4/1059/21059/78/30078/31234/1234/10013/24133/23194/23195/23196/23197 '
        'solo para su '
        'destinatario/dueño autenticado');
    return;
  }
  session.ponerSuscripcion(ws, subId, filters);
  final authenticated = session.autenticados[ws] ?? const <String>{};
  // NIP-29: a private/hidden group is not served to non-members.
  final hidden = gruposOcultos(session, authenticated);
  // Ids + size first (consultarIdsConMas): the JSON texts built
  // by SQLite are fetched in batches when sending; the whole
  // result is never materialized (a REQ with limit=1000 of
  // 90 KB events retained ~90 MB while the client was not
  // reading, see banco/bench_req_memoria.py).
  final (:ids, hayMas: hasMore) = session.almacen.consultarIdsConMas(filters,
      autenticados: authenticated,
      ocultarGrupos: hidden.mensajes,
      ocultarMetadatosGrupos: hidden.metadatos);
  // Byte prefix built once: events arrive as UTF-8 bytes from
  // SQLite (bytesByIds) and prefix+bytes+']' is assembled
  // without materializing or re-encoding each event's JSON.
  final prefix = utf8.encode('["EVENT",${jsonEncode(subId)},');
  // NIP-67 completeness hint: more if something stayed unsent
  // (own cap or limit), auth if there are hidden 1059s that
  // could be seen once authenticated, finish if everything was
  // sent. consultarIdsConMas knows from the limit+1 row without
  // counting every match; the exact COUNT(*) only runs when
  // hasMore is null (overlap between filters or limit: 0).
  final hints = <String>[];
  if (hasMore ??
      session.almacen.count(filters,
              autenticados: authenticated,
              ocultarGrupos: hidden.mensajes,
              ocultarMetadatosGrupos: hidden.metadatos) >
          ids.length) {
    hints.add('more');
  }
  // Only if there can be hidden ones: some filter matches 1059
  // (no kinds, or with 1059) or there are private groups to
  // hide. A kinds[1] REQ without private groups does not even
  // pay the existence check, and it is a LIMIT 1 existence
  // check, not collecting recipients and recounting (see
  // hasAuthHidden: ~134 ms/REQ with 20,000 wraps).
  final canMatch1059 = filters.any((f) =>
      f.kinds == null ||
      f.kinds!.contains(1059) ||
      requestsDirectMessage(f.kinds) ||
      requestsDataApp(f.kinds) ||
      requestsDraft(f.kinds));
  final mayHideGroups =
      hidden.mensajes.isNotEmpty || hidden.metadatos.isNotEmpty;
  final needsAuth = authenticated.isEmpty &&
      (canMatch1059 || mayHideGroups) &&
      session.almacen.hasAuthHidden(filters,
          ocultarGrupos: hidden.mensajes,
          ocultarMetadatosGrupos: hidden.metadatos);
  if (needsAuth) hints.add('auth');
  if (hints.isEmpty) hints.add('finish');
  // Batched sending with backpressure (output_queue.dart): a REQ
  // can return 10 filters x 1,000 events and queueing it all at
  // once would make a client that does read look like a slow
  // consumer. Each batch is fetched from SQLite, sent, and the
  // queue is awaited to drain before fetching the next: what is
  // retained is one batch + the bounded queue, not the whole
  // result. The batch targets cap/8 bytes and adapts to the
  // previous batch's real bytes (without asking for the size in
  // the id query, which broke the index-only scan): it starts
  // with as many ids as fit the batch even if all were maximum
  // events — with a small queue cap, starting at 32 saturated
  // and cut off the honest client (test/limites_test.dart,
  // large REQ). If the client closes or replaces the
  // subscription meanwhile, the reply is abandoned.
  bool stillLive() => identical(session.clientes[ws]?[subId], filters);
  final batchTarget = session.topeColaSalida ~/ 8;
  var from = 0;
  var count = (batchTarget ~/ session.config.maxMessage).clamp(1, 32);
  while (from < ids.length) {
    final to = from + count > ids.length ? ids.length : from + count;
    final texts = session.almacen.bytesByIds(ids.sublist(from, to));
    var bytes = 0;
    for (var i = from; i < to; i++) {
      final text = texts[ids[i]];
      if (text != null) {
        bytes += text.length;
        session.enviarBytes(
            ws,
            (BytesBuilder(copy: false)
                  ..add(prefix)
                  ..add(text)
                  ..addByte(0x5D)) // ']'
                .takeBytes());
      }
    }
    from = to;
    if (bytes > 0) {
      count = (count * batchTarget ~/ bytes).clamp(1, 1000);
    }
    if (from < ids.length) {
      await session.esperarDrenaje(ws);
      if (!stillLive()) return;
    }
  }
  if (!stillLive()) return;
  // NIP-43: asking for 28935 generates an ephemeral invite
  // signed by the relay, only for whoever asked. Bounded (see
  // limites.dart): one live per connection — repeating the REQ
  // reuses the same event, with no new claims row or signature
  // — and a global ceiling of pending claims; without an
  // identity the claim is not created (before, the orphan row
  // stayed with no invite).
  if (filters.any((f) => f.kinds?.contains(28935) ?? false)) {
    final previous = session.invitaciones[ws];
    final previousClaim = previous?.tags
        .where((t) => t.length >= 2 && t[0] == 'claim')
        .map((t) => t[1])
        .firstOrNull;
    if (previous != null &&
        previousClaim != null &&
        session.gestion.claimValido(previousClaim)) {
      session.enviar(ws, ['EVENT', subId, previous.toJson()]);
    } else if (session.identidad != null &&
        session.gestion.claimCount() < session.topeClaimsPendientes) {
      final rnd = Random.secure();
      final claim = List.generate(
          16, (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      session.gestion.crearClaim(claim);
      final inv = invite(session, claim);
      if (inv != null) {
        session.invitaciones[ws] = inv;
        session.enviar(ws, ['EVENT', subId, inv.toJson()]);
      }
    } else if (session.identidad != null) {
      session.enviar(ws, [
        'NOTICE',
        'rate-limited: demasiadas invitaciones pendientes '
            '(máximo ${session.topeClaimsPendientes})'
      ]);
    }
  }
  if (needsAuth) session.emitirDesafio(ws);
  session.enviar(ws, ['EOSE', subId, hints]);
}
