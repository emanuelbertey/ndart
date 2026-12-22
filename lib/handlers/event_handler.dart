/// Handler for the EVENT message: validates, stores and
/// broadcasts. The shape-validator chain lives in
/// content/social/media/list_validators.dart (in
/// that order, with the NIP-29 group module in the middle, as
/// always), the entry gates in event_gates.dart and the
/// live broadcast in event_broadcast.dart. What stays here is
/// the flow: parsing, signature (isolate pool), gates, chain,
/// special kinds (5/62/43), storing and broadcasting.
library;

import 'dart:convert';
import '../ws_connection.dart';

import '../access.dart';
import '../event.dart';
import '../expiration.dart';
import '../group_cache.dart';
import '../group_moderation.dart';
import '../group_validation.dart';
import '../hex.dart';
import '../limits.dart';
import '../pakrr.dart';
import '../verification_pool.dart';
import '../session.dart';
import '../vanish.dart';
import '../verify.dart';
import 'event_broadcast.dart';
import 'secondary_signatures.dart';
import 'event_gates.dart';
import 'content_validators.dart';
import 'list_validators.dart';
import 'media_validators.dart';
import 'social_validators.dart';

/// Handles an incoming EVENT message on [ws]: parses the event,
/// applies the cheap caps (tags, future created_at), the
/// exact-duplicate shortcut, format/id validation and the
/// Schnorr signature (isolate pool, or synchronous when the
/// pool is disabled), and queues the rest in arrival order to
/// store and broadcast. Replies OK true/false per NIP-01 (or
/// NOTICE when there is not even an id), and rate-limited when
/// the verification queue or the event chain is full.
/// Outcome of [preVerifyEvent] on a WS worker isolate.
enum PreVerify {
  /// Outer signature verified in the worker; forward to
  /// the writer with the pre-verified flag.
  verified,

  /// Not verified here (malformed, capped, exact
  /// duplicate or bad format): forward untouched and
  /// the writer replies exactly as in single-isolate
  /// mode.
  forward,

  /// Signature invalid: the worker already replied
  /// OK false; do not forward.
  rejected,
}

/// WS worker pre-verification (ws_workers.dart): the
/// isolate that received the EVENT checks the outer
/// Schnorr signature itself, synchronously (~1.6 ms
/// measured), instead of the event travelling to the
/// main isolate's verification pool. Cheap caps run
/// first in the same order as [handleEvent], so every
/// rejection keeps its exact reason; anything this
/// does not verify is forwarded untouched. Secondary
/// signatures (delegation, embedded) still go to the
/// writer's pool. The per-isolate signature cache
/// makes repeats free here too.
PreVerify preVerifyEvent(
  Session session,
  WsConnection ws,
  List<dynamic> message, {
  Event? parsedEvent,
}) {
  final event =
      parsedEvent ?? (message.length >= 2 ? Event.fromJson(message[1]) : null);
  if (event == null) return PreVerify.forward;
  if (event.tags.length > session.config.maxTags) {
    return PreVerify.forward;
  }
  if (event.createdAt >
      DateTime.now().millisecondsSinceEpoch ~/ 1000 + maxCreatedAtLeadSeconds) {
    return PreVerify.forward;
  }
  // Exact duplicate: the writer's shortcut needs no
  // signature check at all.
  if (session.store.isExactDuplicate(event)) return PreVerify.forward;
  if (event.validateWithoutSignature() != null) {
    return PreVerify.forward;
  }
  final cached = Event.signatureInCache(event.id, event.sig);
  if (cached == true) return PreVerify.verified;
  final valid =
      cached ?? verifySignature(event.pubkey, hexToBytes(event.id), event.sig);
  if (cached == null) {
    Event.storeSignatureInCache(event.id, event.sig, valid);
  }
  if (!valid) {
    session.send(ws, [
      'OK',
      event.id,
      false,
      'invalid: firma Schnorr no verifica',
    ]);
    return PreVerify.rejected;
  }
  return PreVerify.verified;
}

void handleEvent(
  Session session,
  WsConnection ws,
  List<dynamic> message, {
  bool signaturePreVerified = false,
  Event? parsedEvent,
}) {
  final event =
      parsedEvent ?? (message.length >= 2 ? Event.fromJson(message[1]) : null);
  if (event == null) {
    // NIP-01: OK is a MUST in reply to EVENT; with an id the
    // reply is OK false, without one only NOTICE is possible.
    final raw = message.length >= 2 ? message[1] : null;
    final id = raw is Map ? raw['id'] : null;
    if (id is String) {
      session.send(ws, [
        'OK',
        boundedEcho(id),
        false,
        'invalid: evento mal formado',
      ]);
    } else {
      session.send(ws, ['NOTICE', 'error: evento mal formado']);
    }
    return;
  }
  // Tag cap before verifying the signature (expensive work).
  if (event.tags.length > session.config.maxTags) {
    session.send(ws, [
      'OK',
      event.id,
      false,
      'invalid: ${event.tags.length} tags, máximo ${session.config.maxTags}',
    ]);
    return;
  }
  // Future cap before hashing/verifying (see limits.dart,
  // maxCreatedAtLeadSeconds): a created_at from year 9999
  // pinned the event on top of every REQ and poisoned its
  // author's replaceable event.
  if (event.createdAt >
      DateTime.now().millisecondsSinceEpoch ~/ 1000 + maxCreatedAtLeadSeconds) {
    session.send(ws, [
      'OK',
      boundedEcho(event.id),
      false,
      'invalid: created_at demasiado en el futuro '
          '(máximo $maxCreatedAtLeadSeconds s de adelanto)',
    ]);
    return;
  }
  // Exact duplicate already stored (field by field against the
  // row, SqliteStore.isExactDuplicate): it already passed
  // hash, signature and shape validators when it came in, so
  // all three are skipped — re-verifying Schnorr saturated the
  // pool (external bench) and re-hashing plus
  // re-validating the shape on the main thread cost ~3.3 ms
  // per large duplicate, with the honest OK at 15-19 s in the
  // middle of a flood (external bench). It
  // still enters the chain in arrival order and _procesar
  // applies the state/time rules (bans, expiration, protected,
  // deletion, groups) as with any other event. A stored id
  // with any differing field does not take the shortcut: it
  // goes on below, where the hash does not match.
  if (session.store.isExactDuplicate(event)) {
    if (session.verificationPool.workers == 0) {
      _process(session, ws, event, exactDuplicate: true);
    } else if (!session.enqueueEvent(
      () async => _process(session, ws, event, exactDuplicate: true),
      isDuplicate: true,
    )) {
      // Chain full (see limits.dart, maxEventChain): the
      // duplicate is already stored, retrying later answers
      // `duplicate`; queueing it without a cap let a duplicate
      // flood pile up work and memory.
      session.send(ws, [
        'OK',
        event.id,
        false,
        'rate-limited: cadena de eventos llena, reintentá',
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
    session.send(ws, ['OK', event.id, false, reason]);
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
  // (external bench: 846 EVENT/s for the same
  // invalid signature against 919/s varying it, and 531 of
  // 800 repeated ephemerals rejected for a full queue).
  final signatureCache = signaturePreVerified
      ? true
      : Event.signatureInCache(event.id, event.sig);
  if (signatureCache == false) {
    session.send(ws, [
      'OK',
      event.id,
      false,
      'invalid: firma Schnorr no verifica',
    ]);
    return;
  }
  if (session.verificationPool.workers == 0) {
    // Pool disabled: synchronous verification, as before,
    // unless the cache already holds it.
    if (signatureCache == null) {
      if (!verifySignature(event.pubkey, hexToBytes(event.id), event.sig)) {
        Event.storeSignatureInCache(event.id, event.sig, false);
        session.send(ws, [
          'OK',
          event.id,
          false,
          'invalid: firma Schnorr no verifica',
        ]);
        return;
      }
      Event.storeSignatureInCache(event.id, event.sig, true);
    }
    _process(session, ws, event);
    return;
  }
  final Future<SignatureResult>? signature;
  if (signatureCache == true) {
    signature = Future.value(SignatureResult.valid);
  } else {
    signature = session.verificationPool
        .verify(event.pubkey, event.id, event.sig)
        ?.then((result) {
          Event.storeSignatureInCache(
            event.id,
            event.sig,
            result == SignatureResult.valid,
          );
          return result;
        });
  }
  if (signature == null) {
    // Backpressure: verification queue full, rejected without
    // verifying or storing (see limits.dart).
    session.send(ws, [
      'OK',
      event.id,
      false,
      'rate-limited: cola de verificación llena, reintentá',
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
  final secondary = sendSecondarySignatures(session.verificationPool, event);
  if (secondary == null) {
    session.send(ws, [
      'OK',
      event.id,
      false,
      'rate-limited: cola de verificación llena, reintentá',
    ]);
    return;
  }
  // The signature is verified now, in parallel; the rest
  // (store, broadcast, OK) runs in arrival order through the
  // session chain, so duplicate, replaceable and deletion
  // semantics do not change.
  final queued = session.enqueueEvent(() async {
    if (await signature == SignatureResult.invalid) {
      session.send(ws, [
        'OK',
        event.id,
        false,
        'invalid: firma Schnorr no verifica',
      ]);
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
    // chain cap (see limits.dart): same backpressure as the
    // pool queue, without storing.
    session.send(ws, [
      'OK',
      event.id,
      false,
      'rate-limited: cadena de eventos llena, reintentá',
    ]);
  }
}

/// Already-verified event: per-NIP rules, store and broadcast.
/// Runs on the main thread and in arrival order. With
/// [exactDuplicate] the shape validators are skipped (pure
/// functions of the event, already passed when it was stored);
/// the state/time gates and the group module still run.
void _process(
  Session session,
  WsConnection ws,
  Event event, {
  bool exactDuplicate = false,
}) {
  // Session statistics: verified events received, counted
  // before the gates so a banned author's traffic still
  // shows in npub_stats (that is who the operator bans).
  session.stats.noteEvent(event.pubkey, event.kind);
  if (!passesEventGates(session, ws, event)) return;
  final g = session.management;
  if (!exactDuplicate) {
    final chainReason = invalidContentReason(event);
    if (chainReason != null) {
      session.send(ws, ['OK', event.id, false, chainReason]);
      return;
    }
  }
  // Operations that read or delete stored state (group
  // moderation, deletion, vanish, access, PAKRR) must see
  // every earlier event committed: flush the write batch
  // first, preserving arrival order (write_batch.dart).
  if (isSpecialGroupEvent(event) ||
      event.kind == 5 ||
      event.kind == 62 ||
      event.kind == 28934 ||
      event.kind == 28936 ||
      event.kind == pakrrKind) {
    session.writeBatch.flush();
  }
  // NIP-29: moderation/join/leave are consumed by the group
  // module; a normal event with a managed-group h tag is
  // validated (member if restricted, supported_kinds, previous,
  // late) and 39000-39005 metadata is signed only by the relay.
  if (handleGroupEvent(session, ws, event)) return;
  final groupReason = invalidGroupEventReason(session, event);
  if (groupReason != null) {
    session.send(ws, ['OK', event.id, false, groupReason]);
    return;
  }
  if (!exactDuplicate) {
    final restReason =
        invalidSocialReason(event) ??
        invalidMediaReason(event, devMode: session.config.devMode) ??
        invalidListsReason(event);
    if (restReason != null) {
      session.send(ws, ['OK', event.id, false, restReason]);
      return;
    }
  }
  // NIP-40: expired (or malformed tag) neither enters nor is
  // broadcast.
  final expiration = Expiration.fromEvent(event);
  if (expiration.error != null) {
    session.send(ws, ['OK', event.id, false, expiration.error]);
    return;
  }
  if (expiration.expired) {
    session.send(ws, [
      'OK',
      event.id,
      false,
      'invalid: evento expirado (NIP-40)',
    ]);
    return;
  }
  // NIP-09: what its author deleted does not come back in.
  if (session.store.isDeleted(event)) {
    session.send(ws, [
      'OK',
      event.id,
      false,
      'blocked: evento borrado por su autor (NIP-09)',
    ]);
    return;
  }
  // NIP-09: kind 5 deletes what it references before being
  // stored and broadcast, so subscribers learn of the deletion.
  if (event.kind == 5) {
    invalidateGroupCache(session);
    final deletionReason = session.store.applyDeletion(event);
    if (deletionReason != null) {
      session.send(ws, ['OK', event.id, false, deletionReason]);
      return;
    }
  }
  // NIP-62: a vanish that applies here deletes everything and
  // leaves a tombstone; the request is stored only in the
  // vanish table, not as an event.
  if (event.kind == 62) {
    if (relaysVanish(event).isEmpty) {
      session.send(ws, [
        'OK',
        event.id,
        false,
        'invalid: vanish sin tag relay (NIP-62)',
      ]);
      return;
    }
    if (vanishApplies(event, session.publicUrl)) {
      invalidateGroupCache(session);
      session.store.applyVanish(event.pubkey, event.createdAt);
      g.recordVanish(event.pubkey, event.createdAt, jsonEncode(event.toJson()));
      session.send(ws, ['OK', event.id, true, '']);
      broadcastEvent(session, event);
      return;
    }
  }
  // NIP-43: ephemeral join/leave with the - tag (NIP-70 auth
  // was already required).
  if (event.kind == 28934 || event.kind == 28936) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if ((now - event.createdAt).abs() > 600) {
      session.send(ws, [
        'OK',
        event.id,
        false,
        'invalid: created_at fuera de ventana (NIP-43)',
      ]);
      return;
    }
    if (event.kind == 28936) {
      final wasMember = g.isMember(event.pubkey);
      g.removeMember(event.pubkey);
      if (wasMember) publishLeave(session, event.pubkey);
      session.send(ws, ['OK', event.id, true, 'info: acceso revocado']);
      return;
    }
    if (g.isMember(event.pubkey)) {
      session.send(ws, ['OK', event.id, true, 'duplicate: ya sos miembro']);
      return;
    }
    final claim = event.tags
        .where((t) => t.length >= 2 && t[0] == 'claim')
        .map((t) => t[1])
        .firstOrNull;
    if (claim == null || !g.isValidClaim(claim)) {
      session.send(ws, [
        'OK',
        event.id,
        false,
        'restricted: invite code inválido',
      ]);
      return;
    }
    g.deleteClaim(claim);
    g.addMember(event.pubkey);
    publishJoin(session, event.pubkey);
    session.send(ws, ['OK', event.id, true, 'info: bienvenido']);
    return;
  }
  // NIP-0A (experimental): the kind 20007 PAKRR signing
  // envelope is only accepted while nip-0a is enabled in
  // relay.toml. It is validated and stored as a signed
  // packet for the gateway, never as an event; with the
  // flag off it is refused like any undeclared kind.
  if (event.kind == pakrrKind) {
    if (!session.config.experimentalEnabled('nip-0a')) {
      session.send(ws, [
        'OK',
        event.id,
        false,
        'blocked: NIP-0A experimental no habilitado '
            '(experimental = ["nip-0a"] en relay.toml)',
      ]);
      return;
    }
    final rejection = session.pakrr.putEvent(event);
    if (rejection != null) {
      session.send(ws, [
        'OK',
        event.id,
        false,
        rejection == PakrrRejection.older
            ? 'duplicate: paquete PAKRR mas nuevo ya guardado'
            : 'invalid: paquete PAKRR invalido (sin tags, '
                  'content base64 de un paquete DNS con '
                  'registros _write TXT ws/wss)',
      ]);
      return;
    }
    session.send(ws, ['OK', event.id, true, '']);
    broadcastEvent(session, event);
    return;
  }
  // Ephemeral (20000-29999): broadcast but not stored.
  if (event.isEphemeral) {
    session.send(ws, ['OK', event.id, true, '']);
    broadcastEvent(session, event);
    return;
  }
  // Group commit (write_batch.dart): the event joins the
  // current frame and OK + broadcast run after the batch
  // commits, in arrival order. A store error for this
  // event alone answers OK false; the rest of the frame
  // still commits.
  session.writeBatch.add(event, (isNew, error) {
    if (error != null) {
      session.send(ws, ['OK', event.id, false, 'error: no se pudo guardar']);
      return;
    }
    if (isNew && event.kind >= 39000 && event.kind <= 39005) {
      invalidateGroupCache(session, event.dIdentifier);
    }
    session.send(ws, [
      'OK',
      event.id,
      true,
      isNew ? '' : 'duplicate: ya estaba',
    ]);
    if (!isNew) return;
    broadcastEvent(session, event);
  });
}
