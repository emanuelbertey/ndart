/// Handler for the AUTH message (NIP-42): validates the kind
/// 22242 event against the connection challenge and marks the
/// pubkey as authenticated on that connection. It replies with
/// OK, as the NIP requires.
///
/// The cheap checks (challenge, relay, freshness) run before the
/// signature, and the Schnorr signature goes to the isolate pool
/// just like EVENT: a forged AUTH never blocks the main thread.
library;

import '../ws_connection.dart';

import '../authentication.dart';
import '../event.dart';
import '../verification_pool.dart';
import '../session.dart';

/// Has this connection already reached the cap of authenticated
/// pubkeys, and would this one be a new entry? (See limits.dart,
/// maxAuthenticatedPerConnection.)
bool _atCap(Session session, WsConnection ws, String pubkey) {
  final authenticated = session.authenticated[ws];
  return authenticated != null &&
      authenticated.length >= session.config.maxAuthenticatedPerConnection &&
      !authenticated.contains(pubkey);
}

String _capReason(Session session) =>
    'blocked: máximo ${session.config.maxAuthenticatedPerConnection} pubkeys '
    'autenticadas por conexión';

/// Handles one AUTH message from a client.
///
/// [message] is the decoded client message, whose second element
/// must be the signed kind 22242 event. A malformed message gets
/// a NOTICE; every other outcome gets an OK reply carrying the
/// event id, a boolean, and a reason string on rejection. On
/// success the event pubkey is recorded as authenticated on [ws]
/// in [session].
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
void handleAuth(Session session, WsConnection ws, List<dynamic> message) {
  final event = message.length >= 2 ? Event.fromJson(message[1]) : null;
  if (event == null) {
    session.send(ws, ['NOTICE', 'error: AUTH mal formado']);
    return;
  }
  final challenge = session.challenges[ws];
  final reason = authReasonWithoutSignature(event, challenge);
  if (reason != null) {
    session.send(ws, ['OK', event.id, false, reason]);
    return;
  }
  // Per-connection pubkey cap, before paying for Schnorr: the
  // challenge is reused, and without a cap the set grew at
  // 20 per second forever (see limits.dart).
  if (_atCap(session, ws, event.pubkey)) {
    session.send(ws, ['OK', event.id, false, _capReason(session)]);
    return;
  }
  // Same id+sig cache as EVENT (see event_handler.dart):
  // authReasonWithoutSignature already proved the id is the hash of
  // the fields, so repeating the same AUTH, valid or with a
  // garbage signature, does not pay Schnorr in the pool again.
  final signatureCache = Event.signatureInCache(event.id, event.sig);
  if (signatureCache == false) {
    session.send(ws, [
      'OK',
      event.id,
      false,
      'invalid: firma Schnorr no verifica',
    ]);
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
    // Backpressure: verification queue full, just like EVENT.
    session.send(ws, [
      'OK',
      event.id,
      false,
      'rate-limited: cola de verificación llena, reintentá',
    ]);
    return;
  }
  signature.then((result) {
    if (result == SignatureResult.invalid) {
      session.send(ws, [
        'OK',
        event.id,
        false,
        'invalid: firma Schnorr no verifica',
      ]);
      return;
    }
    // While verification ran, the connection may have closed or
    // asked for a new challenge: never authenticate against an
    // old challenge, nor recreate state for a forgotten
    // connection.
    if (!session.clients.containsKey(ws) ||
        session.challenges[ws] != challenge) {
      session.send(ws, [
        'OK',
        event.id,
        false,
        'auth-required: el desafío AUTH ya no es el de esta conexión',
      ]);
      return;
    }
    // Re-check the cap: a burst of AUTH messages verifies in
    // parallel and each one saw room on entry; the set never
    // exceeds the maximum even if the whole burst is new keys.
    if (_atCap(session, ws, event.pubkey)) {
      session.send(ws, ['OK', event.id, false, _capReason(session)]);
      return;
    }
    session.authenticated.putIfAbsent(ws, () => {}).add(event.pubkey);
    // Before the OK: a worker isolate mirrors this to the
    // main isolate first, so an EVENT the client sends
    // right after the OK already sees the authentication
    // in the main isolate's gates (ws_workers.dart).
    session.onAuthenticated?.call(ws, event.pubkey);
    session.send(ws, ['OK', event.id, true, '']);
  });
}
