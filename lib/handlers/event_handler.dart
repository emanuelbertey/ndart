/// Handler for the EVENT message: validates, stores and
/// broadcasts. The shape-validator chain lives in
/// validadores_contenido/sociales/multimedia/lists.dart (in
/// that order, with the NIP-29 group module in the middle, as
/// always), the entry gates in event_gates.dart and the
/// live broadcast in event_broadcast.dart. What stays here is
/// the flow: parsing, signature (isolate pool), gates, chain,
/// special kinds (5/62/43), storing and broadcasting.
library;

import 'dart:convert';
import '../conexion_ws.dart';

import '../access.dart';
import '../event.dart';
import '../expiration.dart';
import '../cache_grupos.dart';
import '../moderacion_grupo.dart';
import '../validacion_grupo.dart';
import '../hex.dart';
import '../limites.dart';
import '../pool_verificacion.dart';
import '../sesion.dart';
import '../vanish.dart';
import '../verify.dart';
import 'event_broadcast.dart';
import 'secondary_signatures.dart';
import 'event_gates.dart';
import 'validadores_contenido.dart';
import 'validadores_listas.dart';
import 'validadores_multimedia.dart';
import 'validadores_sociales.dart';

/// Handles an incoming EVENT message on [ws]: parses the event,
/// applies the cheap caps (tags, future created_at), the
/// exact-duplicate shortcut, format/id validation and the
/// Schnorr signature (isolate pool, or synchronous when the
/// pool is disabled), and queues the rest in arrival order to
/// store and broadcast. Replies OK true/false per NIP-01 (or
/// NOTICE when there is not even an id), and rate-limited when
/// the verification queue or the event chain is full.
void handleEvent(Sesion session, ConexionWs ws, List<dynamic> message) {
  final event = message.length >= 2 ? Event.fromJson(message[1]) : null;
  if (event == null) {
    // NIP-01: OK is a MUST in reply to EVENT; with an id the
    // reply is OK false, without one only NOTICE is possible.
    final raw = message.length >= 2 ? message[1] : null;
    final id = raw is Map ? raw['id'] : null;
    if (id is String) {
      session.enviar(
          ws, ['OK', ecoAcotado(id), false, 'invalid: evento mal formado']);
    } else {
      session.enviar(ws, ['NOTICE', 'error: evento mal formado']);
    }
    return;
  }
  // Tag cap before verifying the signature (expensive work).
  if (event.tags.length > session.config.maxTags) {
    session.enviar(ws, [
      'OK',
      event.id,
      false,
      'invalid: ${event.tags.length} tags, máximo ${session.config.maxTags}'
    ]);
    return;
  }
  // Future cap before hashing/verifying (see limites.dart,
  // maxAdelantoCreatedAtSegundos): a created_at from year 9999
  // pinned the event on top of every REQ and poisoned its
  // author's replaceable event.
  if (event.createdAt >
      DateTime.now().millisecondsSinceEpoch ~/ 1000 +
          maxAdelantoCreatedAtSegundos) {
    session.enviar(ws, [
      'OK',
      ecoAcotado(event.id),
      false,
      'invalid: created_at demasiado en el futuro '
          '(máximo $maxAdelantoCreatedAtSegundos s de adelanto)'
    ]);
    return;
  }
  // Exact duplicate already stored (field by field against the
  // row, SqliteStore.isExactDuplicate): it already passed
  // hash, signature and shape validators when it came in, so
  // all three are skipped — re-verifying Schnorr saturated the
  // pool (banco/bench_duplicado.py) and re-hashing plus
  // re-validating the shape on the main thread cost ~3.3 ms
  // per large duplicate, with the honest OK at 15-19 s in the
  // middle of a flood (banco/bench_duplicado_cadena.py). It
  // still enters the chain in arrival order and _procesar
  // applies the state/time rules (bans, expiration, protected,
  // deletion, groups) as with any other event. A stored id
  // with any differing field does not take the shortcut: it
  // goes on below, where the hash does not match.
  if (session.almacen.isExactDuplicate(event)) {
    if (session.poolVerificacion.trabajadores == 0) {
      _process(session, ws, event, exactDuplicate: true);
    } else if (!session.encadenarEvento(
        () async => _process(session, ws, event, exactDuplicate: true),
        esDuplicado: true)) {
      // Chain full (see limites.dart, maxCadenaEventos): the
      // duplicate is already stored, retrying later answers
      // `duplicate`; queueing it without a cap let a duplicate
      // flood pile up work and memory.
      session.enviar(ws, [
        'OK',
        event.id,
        false,
        'rate-limited: cadena de eventos llena, reintentá'
      ]);
    }
    return;
  }
  // Format and id on this thread; the Schnorr signature, the
  // expensive part, goes to the isolate pool. The per-connection
  // rate limit was already applied before parsing (relay.dart),
  // so flooding does not fill the verification queue for free.
  final reason = event.validateWithoutSignature();
  if (reason != null) {
    session.enviar(ws, ['OK', event.id, false, reason]);
    return;
  }
  // The outer signature also goes through the id+sig cache in
  // event.dart (the id is already the hash of the fields, so
  // the same id+sig is the same verification): before, only
  // embedded signatures seeded it, and repeating the same
  // event with an invalid signature — or the same valid
  // ephemeral, which is not stored and misses the duplicate
  // shortcut — paid one Schnorr check in the pool per
  // repetition, just like varying the garbage, filling the
  // queue until honest clients were rate-limited
  // (banco/bench_firma_repetida.py: 846 EVENT/s for the same
  // invalid signature against 919/s varying it, and 531 of
  // 800 repeated ephemerals rejected for a full queue).
  final signatureCache = Event.signatureInCache(event.id, event.sig);
  if (signatureCache == false) {
    session.enviar(
        ws, ['OK', event.id, false, 'invalid: firma Schnorr no verifica']);
    return;
  }
  if (session.poolVerificacion.trabajadores == 0) {
    // Pool disabled: synchronous verification, as before,
    // unless the cache already holds it.
    if (signatureCache == null) {
      if (!verifySignature(event.pubkey, hexToBytes(event.id), event.sig)) {
        Event.storeSignatureInCache(event.id, event.sig, false);
        session.enviar(
            ws, ['OK', event.id, false, 'invalid: firma Schnorr no verifica']);
        return;
      }
      Event.storeSignatureInCache(event.id, event.sig, true);
    }
    _process(session, ws, event);
    return;
  }
  final Future<ResultadoFirma>? signature;
  if (signatureCache == true) {
    signature = Future.value(ResultadoFirma.valida);
  } else {
    signature = session.poolVerificacion
        .verificar(event.pubkey, event.id, event.sig)
        ?.then((result) {
      Event.storeSignatureInCache(
          event.id, event.sig, result == ResultadoFirma.valida);
      return result;
    });
  }
  if (signature == null) {
    // Backpressure: verification queue full, rejected without
    // verifying or storing (see limites.dart).
    session.enviar(ws, [
      'OK',
      event.id,
      false,
      'rate-limited: cola de verificación llena, reintentá'
    ]);
    return;
  }
  // Secondary signatures (delegation token, embedded
  // event) also go to the pool, in parallel with the outer
  // one: the validators verified them synchronously on the
  // main thread and varying the garbage in every EVENT
  // forced one Schnorr check per event there (see
  // secondary_signatures.dart). A full queue means the same
  // backpressure as the outer signature, without storing.
  final secondary = sendSecondarySignatures(session.poolVerificacion, event);
  if (secondary == null) {
    session.enviar(ws, [
      'OK',
      event.id,
      false,
      'rate-limited: cola de verificación llena, reintentá'
    ]);
    return;
  }
  // The signature is verified now, in parallel; the rest
  // (store, broadcast, OK) runs in arrival order through the
  // session chain, so duplicate, replaceable and deletion
  // semantics do not change.
  final queued = session.encadenarEvento(() async {
    if (await signature == ResultadoFirma.invalida) {
      session.enviar(
          ws, ['OK', event.id, false, 'invalid: firma Schnorr no verifica']);
      return;
    }
    // Await the secondary ones in here: they seed their
    // cache and the validator finds them without
    // re-verifying synchronously. The chain waits, the
    // main thread does not.
    await Future.wait(secondary);
    _process(session, ws, event);
  });
  if (!queued) {
    // Only if the configured verification queue exceeds the
    // chain cap (see limites.dart): same backpressure as the
    // pool queue, without storing.
    session.enviar(ws, [
      'OK',
      event.id,
      false,
      'rate-limited: cadena de eventos llena, reintentá'
    ]);
  }
}

/// Already-verified event: per-NIP rules, store and broadcast.
/// Runs on the main thread and in arrival order. With
/// [exactDuplicate] the shape validators are skipped (pure
/// functions of the event, already passed when it was stored);
/// the state/time gates and the group module still run.
void _process(Sesion session, ConexionWs ws, Event event,
    {bool exactDuplicate = false}) {
  if (!passesEventGates(session, ws, event)) return;
  final g = session.gestion;
  if (!exactDuplicate) {
    final chainReason = motivoContenidoInvalido(event);
    if (chainReason != null) {
      session.enviar(ws, ['OK', event.id, false, chainReason]);
      return;
    }
  }
  // NIP-29: moderation/join/leave are consumed by the group
  // module; a normal event with a managed-group h tag is
  // validated (member if restricted, supported_kinds, previous,
  // late) and 39000-39005 metadata is signed only by the relay.
  if (manejarEventoGrupo(session, ws, event)) return;
  final groupReason = motivoEventoGrupo(session, event);
  if (groupReason != null) {
    session.enviar(ws, ['OK', event.id, false, groupReason]);
    return;
  }
  if (!exactDuplicate) {
    final restReason = motivoSocialInvalido(event) ??
        motivoMultimediaInvalido(event) ??
        motivoListasInvalido(event);
    if (restReason != null) {
      session.enviar(ws, ['OK', event.id, false, restReason]);
      return;
    }
  }
  // NIP-40: expired (or malformed tag) neither enters nor is
  // broadcast.
  final expiration = Expiration.fromEvent(event);
  if (expiration.error != null) {
    session.enviar(ws, ['OK', event.id, false, expiration.error]);
    return;
  }
  if (expiration.expired) {
    session.enviar(
        ws, ['OK', event.id, false, 'invalid: evento expirado (NIP-40)']);
    return;
  }
  // NIP-09: what its author deleted does not come back in.
  if (session.almacen.isDeleted(event)) {
    session.enviar(ws, [
      'OK',
      event.id,
      false,
      'blocked: evento borrado por su autor (NIP-09)'
    ]);
    return;
  }
  // NIP-09: kind 5 deletes what it references before being
  // stored and broadcast, so subscribers learn of the deletion.
  if (event.kind == 5) {
    invalidarCacheGrupo(session);
    final deletionReason = session.almacen.applyDeletion(event);
    if (deletionReason != null) {
      session.enviar(ws, ['OK', event.id, false, deletionReason]);
      return;
    }
  }
  // NIP-62: a vanish that applies here deletes everything and
  // leaves a tombstone; the request is stored only in the
  // vanish table, not as an event.
  if (event.kind == 62) {
    if (relaysVanish(event).isEmpty) {
      session.enviar(ws,
          ['OK', event.id, false, 'invalid: vanish sin tag relay (NIP-62)']);
      return;
    }
    if (vanishApplies(event, session.publicUrl)) {
      invalidarCacheGrupo(session);
      session.almacen.applyVanish(event.pubkey, event.createdAt);
      g.registrarVanish(
          event.pubkey, event.createdAt, jsonEncode(event.toJson()));
      session.enviar(ws, ['OK', event.id, true, '']);
      broadcastEvent(session, event);
      return;
    }
  }
  // NIP-43: ephemeral join/leave with the - tag (NIP-70 auth
  // was already required).
  if (event.kind == 28934 || event.kind == 28936) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if ((now - event.createdAt).abs() > 600) {
      session.enviar(ws, [
        'OK',
        event.id,
        false,
        'invalid: created_at fuera de ventana (NIP-43)'
      ]);
      return;
    }
    if (event.kind == 28936) {
      final wasMember = g.esMiembro(event.pubkey);
      g.quitarMiembro(event.pubkey);
      if (wasMember) publishLeave(session, event.pubkey);
      session.enviar(ws, ['OK', event.id, true, 'info: acceso revocado']);
      return;
    }
    if (g.esMiembro(event.pubkey)) {
      session.enviar(ws, ['OK', event.id, true, 'duplicate: ya sos miembro']);
      return;
    }
    final claim = event.tags
        .where((t) => t.length >= 2 && t[0] == 'claim')
        .map((t) => t[1])
        .firstOrNull;
    if (claim == null || !g.claimValido(claim)) {
      session.enviar(
          ws, ['OK', event.id, false, 'restricted: invite code inválido']);
      return;
    }
    g.borrarClaim(claim);
    g.agregarMiembro(event.pubkey);
    publishJoin(session, event.pubkey);
    session.enviar(ws, ['OK', event.id, true, 'info: bienvenido']);
    return;
  }
  // Ephemeral (20000-29999): broadcast but not stored.
  final isNew = event.isEphemeral || session.almacen.save(event);
  if (isNew && event.kind >= 39000 && event.kind <= 39005) {
    invalidarCacheGrupo(session, event.dIdentifier);
  }
  session
      .enviar(ws, ['OK', event.id, true, isNew ? '' : 'duplicate: ya estaba']);
  if (!isNew) return;
  broadcastEvent(session, event);
}
