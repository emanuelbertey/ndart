/// NIP-26, relay side: delegated signing with the
/// `delegation` tag.
///
/// Spec shape: `["delegation", &lt;delegator pubkey&gt;,
/// &lt;conditions&gt;, &lt;token&gt;]`, where the token is the
/// delegator's Schnorr signature (64 bytes hex) over
/// `sha256("nostr:delegation:&lt;delegate pubkey&gt;:&lt;conditions&gt;")`
/// and the delegate signs the event with its own key.
/// Conditions are joined by `&amp;`: `kind=&lt;n&gt;` (with several
/// of them, the event kind only has to be one of them, as in
/// the spec example `kind=0&amp;kind=1`) and strict bounds
/// `created_at&gt;&lt;ts&gt;` / `created_at&lt;&lt;ts&gt;`, all of which
/// must hold. With no conditions there is no valid
/// delegation: it would be an unbounded permission, and
/// client implementations refuse to create one.
///
/// The spec is marked `unrecommended` ("adds unnecessary
/// burden for little gain"), but when the tag is present it
/// claims someone else signed for it: a token that does not
/// verify, or conditions the event does not meet, are a
/// false attribution to the delegator, so the relay rejects
/// the event instead of storing and broadcasting it as if
/// delegated. Without the tag, the event is accepted as
/// usual. The event is stored under the delegate's pubkey,
/// who is who signed it (NIP-01); the spec does not ask to
/// index it under the delegator, attribution is up to the
/// client reading the tag. Since it is not a single-letter
/// tag, it cannot be filtered by `#delegation` (NIP-01/12).
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'keys.dart';
import 'event.dart';
import 'hex.dart';
import 'cache_lru.dart';
import 'relay_config.dart';
import 'verify.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _hex128 = RegExp(r'^[0-9a-f]{128}$');
final _condKind = RegExp(r'^kind=(\d+)$');
final _createdCondition = RegExp(r'^created_at([<>])(\d+)$');

/// Builds the tag, signing the token with the delegator's
/// key; [conditions] is used exactly as it will travel in
/// the event (for example `kind=1&amp;created_at&gt;1700000000`).
/// [delegatePubkey] is the delegate's hex pubkey, the one
/// that will sign the event itself.
List<String> delegationTag(
  NostrKeys delegator,
  String delegatePubkey,
  String conditions,
) {
  final digest = sha256
      .convert(utf8.encode('nostr:delegation:$delegatePubkey:$conditions'))
      .bytes;
  return [
    'delegation',
    delegator.publicKey,
    conditions,
    delegator.sign(digest),
  ];
}

/// Null when the event is well formed under NIP-26 (or
/// carries no `delegation` tag at all); otherwise the
/// rejection reason. Checks, in order: a single well-shaped
/// tag, hex delegator pubkey and token, non-empty supported
/// conditions met by the event kind and `created_at`, and
/// finally that the token verifies against the delegator
/// pubkey, the event pubkey and the exact conditions.
String? invalidDelegationReason(Event event) {
  if (!event.hasTag('delegation')) return null;
  List<String>? tag;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'delegation') continue;
    if (tag != null) {
      return 'invalid: tag delegation duplicado (NIP-26)';
    }
    tag = t;
  }
  final t = tag!;
  if (t.length != 4) {
    return 'invalid: tag delegation debe ser '
        '["delegation", <pubkey>, <condiciones>, <token>] '
        '(NIP-26)';
  }
  final delegator = t[1];
  final conditions = t[2];
  final token = t[3];
  if (!_hex64.hasMatch(delegator)) {
    return 'invalid: pubkey delegante no es hex de 32 bytes '
        '(NIP-26)';
  }
  if (!_hex128.hasMatch(token)) {
    return 'invalid: token de delegación no es firma hex de '
        '64 bytes (NIP-26)';
  }
  if (conditions.isEmpty) {
    return 'invalid: delegación sin condiciones (NIP-26)';
  }
  final allowedKinds = <int>{};
  for (final condition in conditions.split('&')) {
    final mk = _condKind.firstMatch(condition);
    if (mk != null) {
      final kind = int.tryParse(mk[1]!);
      if (kind == null) {
        return 'invalid: condición kind fuera de rango '
            '(NIP-26)';
      }
      allowedKinds.add(kind);
      continue;
    }
    final mc = _createdCondition.firstMatch(condition);
    if (mc != null) {
      final bound = int.tryParse(mc[2]!);
      if (bound == null) {
        return 'invalid: condición created_at fuera de rango '
            '(NIP-26)';
      }
      final holds = mc[1] == '>'
          ? event.createdAt > bound
          : event.createdAt < bound;
      if (!holds) {
        return 'invalid: created_at fuera de las condiciones '
            'de delegación (NIP-26)';
      }
      continue;
    }
    return 'invalid: condición de delegación no soportada '
        '(NIP-26)';
  }
  if (allowedKinds.isNotEmpty && !allowedKinds.contains(event.kind)) {
    return 'invalid: kind ${event.kind} fuera de las '
        'condiciones de delegación (NIP-26)';
  }
  // Only now the expensive part: the token binds delegator,
  // delegate and the exact conditions, so changing any of
  // them invalidates it. The result is cached with a bounded
  // budget, as in Event.validate: the same tag travels on
  // every note from the delegate and on every re-publication
  // of the exact duplicate (which skips the outer signature),
  // so without the cache every EVENT paid the synchronous
  // Schnorr check on the main thread. The key is fixed-size
  // (delegator + digest + token, all hex validated above):
  // the raw conditions can take almost the whole message and
  // are not retained in the cache. The kind/created_at
  // conditions were already checked above, outside the
  // cache: what is cached is only whether the token verifies
  // for that digest.
  final digest = delegationDigest(event.pubkey, conditions);
  final key = delegationTokenKey(delegator, digest, token);
  var valid = _verifiedTokens[key];
  if (valid == null) {
    valid = verifySignature(delegator, digest, token);
    _verifiedTokens.save(key, valid);
  }
  if (!valid) {
    return 'invalid: token de delegación no verifica '
        '(NIP-26)';
  }
  return null;
}

/// The digest the token signs: SHA-256 of
/// `nostr:delegation:<delegate>:<conditions>`.
List<int> delegationDigest(String delegatePubkey, String conditions) => sha256
    .convert(utf8.encode('nostr:delegation:$delegatePubkey:$conditions'))
    .bytes;

/// The token-cache key for (delegator, digest, token):
/// fixed size, without retaining the raw conditions.
String delegationTokenKey(String delegator, List<int> digest, String token) =>
    '$delegator:${bytesToHex(digest)}:$token';

/// The delegation token of [event] ready to verify on
/// another isolate, or null when it carries no single
/// well-shaped `delegation` tag. The EVENT handler uses it
/// to send the token to the pool only when it is missing
/// from the cache.
({String delegator, List<int> digest, String token, String key})?
delegationToken(Event event) {
  if (!event.hasTag('delegation')) return null;
  List<String>? tag;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'delegation') continue;
    if (tag != null) return null; // duplicate: the validator rejects it
    tag = t;
  }
  final t = tag!;
  if (t.length != 4 ||
      !_hex64.hasMatch(t[1]) ||
      t[2].isEmpty ||
      !_hex128.hasMatch(t[3])) {
    return null;
  }
  final digest = delegationDigest(event.pubkey, t[2]);
  return (
    delegator: t[1],
    digest: digest,
    token: t[3],
    key: delegationTokenKey(t[1], digest, t[3]),
  );
}

/// The cached result of the token under [key], or null
/// if it was never verified.
bool? cachedDelegationToken(String key) => _verifiedTokens[key];

/// Stores in the cache the token result under [key]
/// computed on another isolate (the pool), so
/// [invalidDelegationReason] finds it instead of
/// re-verifying synchronously.
void cacheDelegationToken(String key, bool valid) =>
    _verifiedTokens.save(key, valid);

/// Token verification result by delegator+digest+token. Own
/// budget: a quarter of the [cache] verification_mb in
/// relay.toml, LRU eviction by bytes (fixed key + overhead).
final _verifiedTokens = CacheLruBytes<String, bool>(
  byteBudget: RelayConfig.current.bytesTokens,
  estimateBytes: (key, _) => key.length + 64,
);
