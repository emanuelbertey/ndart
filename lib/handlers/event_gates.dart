/// Entry gates for an already verified EVENT: NIP-98, PoW
/// NIP-13, bans/allowlist NIP-86, vanish NIP-62, protected
/// events NIP-70 and authenticated-owner checks NIP-78/37.
/// If a gate rejects the event, it sends the OK reply (and
/// the AUTH challenge when it applies) and returns false.
library;

import '../ws_connection.dart';

import '../draft.dart';
import '../app_data.dart';
import '../event.dart';
import '../pow.dart';
import '../protected.dart';
import '../session.dart';

/// Runs every entry gate for [event] on connection [ws] of
/// [session], in order: NIP-98 HTTP auth tokens (kind 27235)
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
bool passesEventGates(Session session, WsConnection ws, Event event) {
  // NIP-98: the HTTP token kind 27235 goes in the
  // Authorization header; it is not published over
  // WebSocket: broadcasting it would hand a valid token
  // (60 s) to any subscriber for replay against the RPC.
  if (event.kind == 27235) {
    session.send(ws, [
      'OK',
      event.id,
      false,
      'invalid: kind 27235 es autorización HTTP (NIP-98), '
          'no se publica por WebSocket',
    ]);
    return false;
  }
  // NIP-13: if the relay requires PoW, without difficulty
  // (real and committed in the nonce tag) it neither enters
  // nor is broadcast.
  final powEventReason = powReason(event, session.minPowDifficulty);
  if (powEventReason != null) {
    session.send(ws, ['OK', event.id, false, powEventReason]);
    return false;
  }
  // NIP-86: pubkey/event/kind bans and the allowlist if
  // one exists. hasAny is served from the in-memory cache:
  // keys() loaded the whole allowlist on every EVENT
  // (see management.dart).
  final g = session.management;
  if (g.has('banpubkey', event.pubkey) ||
      g.has('banevent', event.id) ||
      g.has('disallowkind', '${event.kind}') ||
      (g.hasAny('allowpubkey') && !g.has('allowpubkey', event.pubkey))) {
    // allowkind is not an exclusive list: it only removes
    // from disallowkind, otherwise allowing one kind would
    // close the relay to every other kind.
    session.send(ws, [
      'OK',
      event.id,
      false,
      'blocked: gestión del relay (NIP-86)',
    ]);
    return false;
  }
  // NIP-62: the vanished does not resurrect up to the
  // vanish created_at.
  final vanishUntil = g.vanishUntil(event.pubkey);
  if (event.kind != 62 &&
      vanishUntil != null &&
      event.createdAt <= vanishUntil) {
    session.send(ws, [
      'OK',
      event.id,
      false,
      'blocked: pubkey desaparecida (NIP-62)',
    ]);
    return false;
  }
  // NIP-70: a repost cannot embed a protected event.
  if (repostEmbedsProtected(event)) {
    session.send(ws, [
      'OK',
      event.id,
      false,
      'invalid: repost con evento protegido embebido (NIP-70)',
    ]);
    return false;
  }
  // NIP-70: a protected event ("-" tag) only enters if
  // this connection is authenticated (NIP-42) as the
  // author. Otherwise, AUTH challenge and auth-required
  // OK, as in the NIP's example flow.
  if (session.config.privateEvents &&
      isProtected(event) &&
      !(session.authenticated[ws]?.contains(event.pubkey) ?? false)) {
    session.issueChallenge(ws);
    session.send(ws, [
      'OK',
      event.id,
      false,
      'auth-required: evento protegido, solo lo publica su autor '
          'autenticado (NIP-70)',
    ]);
    return false;
  }
  // NIP-78: app data 78/30078 is only published by its
  // authenticated owner (NIP-42); without that, AUTH
  // challenge and auth-required OK, and nothing is stored.
  if (session.config.privateEvents &&
      isDataApp(event.kind) &&
      !(session.authenticated[ws]?.contains(event.pubkey) ?? false)) {
    session.issueChallenge(ws);
    session.send(ws, [
      'OK',
      event.id,
      false,
      'auth-required: datos de app, solo los publica su dueño '
          'autenticado (NIP-78)',
    ]);
    return false;
  }
  // NIP-37: draft 31234 / checkpoint 1234 / private relays
  // 10013 are only published by their authenticated author
  // (NIP-42), like app data; without that, AUTH challenge
  // and nothing is stored.
  if (session.config.privateEvents &&
      isDraft(event.kind) &&
      !(session.authenticated[ws]?.contains(event.pubkey) ?? false)) {
    session.issueChallenge(ws);
    session.send(ws, [
      'OK',
      event.id,
      false,
      'auth-required: borrador, solo lo publica su autor '
          'autenticado (NIP-37)',
    ]);
    return false;
  }
  return true;
}
