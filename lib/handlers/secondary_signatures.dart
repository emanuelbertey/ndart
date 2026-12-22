/// Secondary signatures of an EVENT, sent to the isolate
/// pool: the NIP-26 delegation token and the embedded
/// event (NIP-18 repost, NIP-57 zap request, NIP-90 DVM
/// job, NIP-72 approved post, NIP-CC proof). The outer
/// signature already goes to the pool, but the secondary
/// ones were verified synchronously on the main thread by
/// the shape validators, only cached by id+sig/token, so
/// varying the garbage in every EVENT forced a synchronous
/// Schnorr check per event on the thread serving
/// WebSocket, SQLite and broadcast. Here they are extracted
/// with the cheap checks and, only when missing from their
/// cache, sent to the same pool in parallel with the outer
/// signature; on return they seed the cache and the usual
/// validator finds the result without re-verifying. If the
/// pool queue is full the handler rejects with
/// `rate-limited`, as with the outer signature. With the
/// pool disabled nothing is sent and the historical
/// synchronous path remains.
library;

import '../delegation.dart';
import '../event.dart';
import '../hex.dart';
import '../limits.dart';
import '../verification_pool.dart';

/// Sends the secondary signatures of [event] missing from
/// cache to [pool] and returns the futures that seed each
/// cache on completion (the handler awaits them inside the
/// chain, before validating). Empty when there is nothing
/// to send; null when the pool queue is full and the EVENT
/// must be rejected `rate-limited` without storing.
List<Future<void>>? sendSecondarySignatures(
  VerificationPool pool,
  Event event,
) {
  if (!pool.active) return const [];
  final futures = <Future<void>>[];

  // Delegation token (any kind): cheap shape check in
  // delegation.dart; the conditions against kind/created_at
  // are tested by the validator outside the cache, as always.
  final token = delegationToken(event);
  if (token != null && cachedDelegationToken(token.key) == null) {
    final signature = pool.verify(
      token.delegator,
      bytesToHex(token.digest),
      token.token,
    );
    if (signature == null) return null;
    futures.add(
      signature.then(
        (result) =>
            cacheDelegationToken(token.key, result == SignatureResult.valid),
      ),
    );
  }

  // Embedded event: a single place depending on the kind, the
  // same one its validator looks at. Extracting it costs the
  // bounded JSON + id hash the validator will repeat; in
  // exchange the Schnorr check leaves the main thread. If the
  // embedded event does not parse or its id does not match,
  // the validator rejects before the signature and nothing is
  // sent here.
  final text = _embeddedText(event);
  if (text != null) {
    final embedded = _embeddedFrom(text);
    if (embedded != null &&
        Event.signatureInCache(embedded.id, embedded.sig) == null) {
      final signature = pool.verify(embedded.pubkey, embedded.id, embedded.sig);
      if (signature == null) return null;
      futures.add(
        signature.then(
          (result) => Event.storeSignatureInCache(
            embedded.id,
            embedded.sig,
            result == SignatureResult.valid,
          ),
        ),
      );
    }
  }
  return futures;
}

/// The JSON text of the embedded event the validator of
/// [event] will verify, or null when its kind embeds none.
String? _embeddedText(Event event) {
  switch (event.kind) {
    case 6: // repost NIP-18: content
    case 16: // generic repost NIP-18: content
    case 4550: // NIP-72 approval: content
      final content = event.content.trim();
      return content.isEmpty ? null : content;
    case 9735: // zap receipt NIP-57: tag description
      return _singleTag(event, 'description');
    case 7516: // log NIP-CC: tag verification
      return _singleTag(event, 'verification');
    default:
      // NIP-90 DVM result/feedback: request tag. The job
      // request (5000-5999) embeds none.
      if (event.kind >= 6000 && event.kind <= 7000) {
        return _singleTag(event, 'request');
      }
      return null;
  }
}

/// The value of the single two-element [name] tag, or
/// null when it is missing, repeated or misshapen.
String? _singleTag(Event event, String name) {
  if (!event.hasTag(name)) return null;
  List<String>? single;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != name) continue;
    if (single != null) return null;
    single = t;
  }
  return single != null && single.length == 2 ? single[1] : null;
}

/// The event embedded in [text] when it parses and its
/// id matches its hash; otherwise null and the validator
/// rejects on shape.
Event? _embeddedFrom(String text) {
  final Event? embedded;
  try {
    embedded = Event.fromJson(boundedJsonDecode(text));
  } catch (_) {
    return null;
  }
  if (embedded == null || embedded.validateWithoutSignature() != null) {
    return null;
  }
  return embedded;
}
