/// NIP-59, relay side: gift wrap.
///
/// Layers: rumor (unsigned, inside) -> seal kind 13 (signed by
/// the real author, tags ALWAYS empty, NIP-44 content) ->
/// gift wrap kind 1059 (throwaway key, `p` tag to the
/// recipient, NIP-44 content holding the seal), or its
/// ephemeral variant kind 21059 (same shape; the relay does
/// NOT store it: NIP-01 ephemeral semantics, 20000-29999).
///
/// What the relay does here:
/// - validates the shape: content shaped like a NIP-44 v2
///   payload (without decrypting: it has no keys), at least
///   one `p` recipient as hex64, no repeats, optional ws/wss
///   relay hint; other routing tags (NIP-13 PoW nonce,
///   NIP-40 expiration) pass through.
/// - the seal 13 is never published on its own: it is an inner
///   layer and broadcasting it would reveal the real author;
///   it only travels inside the wrap (like the NIP-98 token
///   27235, it does not go over WS).
/// - serves 1059 only to its NIP-42 authenticated recipient in
///   REQ/COUNT/negentropy/broadcast (SQL gate in
///   sqlite_store + event_handler), and the ephemeral 21059
///   only live to its authenticated recipient: asking for it
///   without auth is auth-required and it is never stored.
/// - deletion: the recipient can delete, with kind 5 (NIP-09),
///   the wrap `p`-tagging them even though the throwaway key
///   signed it, and the tombstone keeps it from coming back
///   (the spec asks this as SHOULD; the NIP-62 vanish already
///   did the same).
library;

import 'event.dart';
import 'hex.dart';
import 'nip44.dart';
import 'relay_url.dart';

/// Gift wrap kinds the relay routes to a recipient.
const kindsGiftWrap = {1059, 21059};

/// Whether [kind] is a gift wrap kind (1059 or 21059).
bool isGiftWrap(int kind) => kindsGiftWrap.contains(kind);

/// Whether the filter explicitly asks for gift wrap (no kinds
/// does not count: a broad REQ is not rejected, the gate
/// hides them instead).
bool requestsGiftWrap(Iterable<int>? kinds) =>
    kinds != null && kinds.any(isGiftWrap);

/// `p` recipients of a wrap (already validated on entry).
List<String> giftWrapRecipients(Event event) => [
  for (final t in event.tags)
    if (t.length >= 2 && t[0] == 'p') t[1],
];

// Recipient pubkeys are checked with the hand scan in
// hex.dart and relay hints with the scan in relay_url.dart:
// the hex64 RegExp plus Uri.tryParse per `p` tag made a
// one-recipient wrap with hint cost ~2.16 us to validate
// against ~0.55 us scanned, AOT, alternating rounds
// (external bench, which also sweeps old
// against new over 61895 cases). Acceptance is unchanged:
// hints outside the common shape fall back to Uri.tryParse.

/// Null if the event is neither seal nor wrap, or if it is
/// well formed; otherwise the rejection reason. For a seal
/// (kind 13) the tags must be empty and the content a valid
/// NIP-44 v2 payload. For a wrap (1059/21059) the content
/// must be a valid NIP-44 v2 payload and there must be at
/// least one `p` tag holding a hex64 recipient pubkey, with
/// no repeated recipient and, when present, a ws/wss relay
/// hint. The relay never decrypts: it has no keys for this.
///
/// With [allowInvalidPayload] (the executable's --dev
/// mode only, RelayConfig.devMode) the NIP-44 payload
/// shape check on the wrap itself is skipped, so
/// benchmark datasets with synthetic wraps are stored
/// and served like any event; the `p` recipient rules
/// and the seal rules stay exactly as they are.
String? invalidGiftWrapReason(Event event, {bool allowInvalidPayload = false}) {
  String invalid(String detail) => 'invalid: $detail (NIP-59)';
  if (event.kind == 13) {
    if (event.tags.isNotEmpty) {
      return invalid('sello kind 13 con tags: deben ir vacíos');
    }
    if (!isValidNip44Payload(event.content)) {
      return invalid('sello kind 13 sin payload NIP-44 v2 válido');
    }
    return null;
  }
  if (!isGiftWrap(event.kind)) return null;
  if (!allowInvalidPayload && !isValidNip44Payload(event.content)) {
    return invalid('gift wrap kind ${event.kind} sin payload NIP-44 v2 válido');
  }
  final recipients = <String>{};
  for (final tag in event.tags) {
    if (tag.isEmpty || tag[0] != 'p') continue;
    if (tag.length < 2 || tag.length > 3 || !isLowercaseHex(tag[1], 64)) {
      return invalid(
        'tag p de gift wrap debe ser pubkey hex64 '
        'con relay hint opcional',
      );
    }
    if (!recipients.add(tag[1])) {
      return invalid('destinatario p repetido en gift wrap');
    }
    if (tag.length == 3 && !isValidRelayUrl(tag[2])) {
      return invalid('relay hint de p en gift wrap no es ws(s)');
    }
  }
  if (recipients.isEmpty) {
    return invalid(
      'gift wrap kind ${event.kind} sin tag p '
      'al destinatario',
    );
  }
  return null;
}
