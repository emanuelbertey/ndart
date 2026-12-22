/// NIP-46, relay side: remote signing (bunker).
///
/// Client and remote signer talk through ephemeral kind 24133
/// events: the client signs with its throwaway key, encrypts
/// the JSON-RPC request (`connect`, `sign_event`, `ping`,
/// `get_public_key`, `nip44_encrypt`, ...) with NIP-44 to the
/// signer's pubkey and p-tags it; the signer replies the same
/// way, p-tagging the client. The relay is only the pipe: it
/// is not a signer, holds nobody's keys and decrypts nothing.
///
/// What the relay does here:
/// - validates the shape: a single `p` tag with a hex64
///   recipient (different from the author, optional ws/wss
///   relay hint) and `content` shaped like a NIP-44 v2 payload
///   (without decrypting). Other tags that would leak metadata
///   (`e`, `t`, ...) are not allowed: only generic routing
///   tags pass (`expiration` NIP-40, `nonce` NIP-13, `-`
///   NIP-70).
/// - does not store it: 24133 is ephemeral (20000-29999,
///   NIP-01), so a later REQ does not resurrect it and COUNT
///   does not see it.
/// - broadcasts it live only to its authenticated recipient
///   (NIP-42), like the ephemeral gift wrap 21059: asking for
///   24133 without auth is auth-required and a broad
///   unauthenticated subscription does not receive it. The
///   content is already encrypted, but who asks whom to sign
///   and when is sensitive metadata that is not given away to
///   any subscriber. Publishing does not require auth: the
///   request is encrypted to the recipient and requiring it
///   does not stop spam (throwaway keys), it only breaks
///   clients.
library;

import 'event.dart';
import 'hex.dart';
import 'nip44.dart';
import 'relay_url.dart';

/// NIP-46 remote-signing request/response kind.
const kindRemoteSigning = 24133;

/// Whether [kind] is the NIP-46 remote-signing kind (24133).
bool isRemoteSigning(int kind) => kind == kindRemoteSigning;

/// Whether a filter explicitly asks for remote signing. With
/// no kinds it does not count: a broad REQ is not rejected,
/// broadcast simply hides these events from it.
bool requestsRemoteSigning(Iterable<int>? kinds) =>
    kinds != null && kinds.any(isRemoteSigning);

/// The `p` recipient of a kind 24133 event (already validated
/// on the way in), or null when it has no `p` tag.
String? remoteSigningRecipient(Event event) {
  for (final t in event.tags) {
    if (t.length >= 2 && t[0] == 'p') return t[1];
  }
  return null;
}

/// Whether [value] contains whitespace, with exactly the
/// character set of the RegExp `\s` this replaces (the
/// ECMAScript set, as in wallet.dart).
bool _hasWhitespace(String value) {
  for (var i = 0; i < value.length; i++) {
    final c = value.codeUnitAt(i);
    if (c <= 0x20) {
      if (c == 0x20 || (c >= 0x09 && c <= 0x0d)) return true;
    } else if (c == 0xa0 ||
        c == 0x1680 ||
        (c >= 0x2000 && c <= 0x200a) ||
        c == 0x2028 ||
        c == 0x2029 ||
        c == 0x202f ||
        c == 0x205f ||
        c == 0x3000 ||
        c == 0xfeff) {
      return true;
    }
  }
  return false;
}

/// Relay hint: ws/wss URL with a host and no whitespace
/// anywhere (the whitespace ban is this validator's own;
/// the shared scan alone would let `Uri.tryParse` accept a
/// space in the path, as contacts and gift wrap do).
bool _isValidRelayUrl(String value) =>
    !_hasWhitespace(value) && isValidRelayUrl(value);

/// Generic routing tags that may accompany the `p` tag.
const _routingTags = {'expiration', 'nonce', '-'};

/// Why [event] is not a well-formed kind 24133, or null when
/// it is not kind 24133 at all or when it is well formed: a
/// valid NIP-44 v2 payload in `content`, exactly one `p` tag
/// with a hex64 recipient other than the author (optional
/// ws/wss relay hint), and no tags beyond generic routing
/// ones. The returned reason is ready to send back in an
/// `OK`/`CLOSED` message.
String? invalidRemoteSigningReason(Event event) {
  if (!isRemoteSigning(event.kind)) return null;
  String invalid(String detail) => 'invalid: $detail (NIP-46)';
  if (!isValidNip44Payload(event.content)) {
    return invalid('kind 24133 sin payload NIP-44 v2 válido en content');
  }
  String? recipient;
  for (final tag in event.tags) {
    if (tag.isEmpty) return invalid('tag vacío en kind 24133');
    if (tag[0] == 'p') {
      if (recipient != null) {
        return invalid(
          'kind 24133 con más de un tag p: '
          'un solo destinatario',
        );
      }
      if (tag.length < 2 || tag.length > 3 || !isLowercaseHex(tag[1], 64)) {
        return invalid(
          'tag p de kind 24133 debe ser pubkey '
          'hex64 con relay hint opcional',
        );
      }
      if (tag.length == 3 && !_isValidRelayUrl(tag[2])) {
        return invalid('relay hint de p en kind 24133 no es ws(s)');
      }
      recipient = tag[1];
    } else if (!_routingTags.contains(tag[0])) {
      return invalid(
        'tag ${tag[0]} en kind 24133: solo va el '
        'p al destinatario y tags de ruteo',
      );
    }
  }
  if (recipient == null) {
    return invalid('kind 24133 sin tag p al destinatario');
  }
  if (recipient == event.pubkey) {
    return invalid('kind 24133 p-tagueado a su propio autor');
  }
  return null;
}
