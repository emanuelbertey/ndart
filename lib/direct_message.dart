/// NIP-04, relay side: legacy encrypted direct message, kind 4.
///
/// The spec is deprecated in favor of NIP-17 (gift wrap), but
/// it is still in use (old clients, NIP-15 marketplace
/// checkout) and its own security notice says it should only
/// be used with relays that use AUTH to restrict who can
/// download kind 4 events: the content is AES-256-CBC
/// encrypted with the ECDH shared x, but author, recipient
/// and time stay in clear text. This relay does that: kind 4
/// is stored, but only served (REQ, COUNT, NEG and live
/// broadcast) to its author or its recipient authenticated
/// with NIP-42; asking for it without auth is auth-required
/// and a broad anonymous filter does not see it (with the
/// NIP-67 `auth` hint). Publishing does not require auth, as
/// in NIP-46/47: the payload is encrypted to the recipient
/// and requiring it only breaks legacy clients, without
/// stopping spam from throwaway keys.
///
/// Shape validated without decrypting (the relay holds
/// nobody's key): `content` is the base64 ciphertext, then
/// `?iv=`, then the base64 iv, with ciphertext a multiple of
/// the AES block size (16) and at least one block, a 16-byte
/// iv, all canonical base64; a single `p` tag to the
/// recipient (hex64, optional ws/wss relay hint; it may be
/// the author themself: a legacy note to self) and at most
/// one `e` tag to the previous message in the conversation.
/// Other tags would leak clear-text metadata (subject,
/// hashtags, mentions): only the generic routing tags also
/// pass (`expiration` NIP-40, `nonce` NIP-13, `-` NIP-70).
library;

import 'dart:convert';

import 'event.dart';
import 'hex.dart';

/// Kind of a NIP-04 encrypted direct message.
const kindDirectMessage = 4;

/// Whether [kind] is a NIP-04 encrypted direct message.
bool isDirectMessage(int kind) => kind == kindDirectMessage;

/// Whether the filter explicitly asks for kind 4 (no kinds
/// does not count: a broad REQ is not rejected, the SQL gate
/// hides it).
bool requestsDirectMessage(Iterable<int>? kinds) =>
    kinds != null && kinds.any(isDirectMessage);

/// The `p` recipient of a kind 4 event (already validated on
/// entry), or null if it has no `p` tag.
String? directMessageRecipient(Event event) {
  for (final t in event.tags) {
    if (t.length >= 2 && t[0] == 'p') return t[1];
  }
  return null;
}

bool _isValidRelayUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty &&
      !value.contains(RegExp(r'\s'));
}

/// NIP-04 shape: `<base64 ciphertext>?iv=<base64 16-byte iv>`,
/// canonical base64 and ciphertext a multiple of the AES
/// block size (16).
bool _isValidNip04Payload(String payload) {
  final parts = payload.split('?iv=');
  if (parts.length != 2) return false;
  try {
    final ciphertext = base64.decode(parts[0]);
    final iv = base64.decode(parts[1]);
    return ciphertext.length >= 16 &&
        ciphertext.length % 16 == 0 &&
        iv.length == 16 &&
        base64.encode(ciphertext) == parts[0] &&
        base64.encode(iv) == parts[1];
  } on FormatException {
    return false;
  }
}

/// Generic routing tags that may accompany the `p`/`e` tags.
const _routingTags = {'expiration', 'nonce', '-'};

/// Null if [event] is not kind 4 or is well formed;
/// otherwise the reason it is invalid, as an `invalid: ...`
/// message naming NIP-04.
String? invalidDirectMessageReason(Event event) {
  if (!isDirectMessage(event.kind)) return null;
  String invalid(String detail) => 'invalid: $detail (NIP-04)';
  if (!_isValidNip04Payload(event.content)) {
    return invalid('kind 4 sin payload NIP-04 válido en content '
        '(<base64 cifrado>?iv=<base64 iv>)');
  }
  String? recipient;
  var previousCount = 0;
  for (final tag in event.tags) {
    if (tag.isEmpty) return invalid('tag vacío en kind 4');
    if (tag[0] == 'p') {
      if (recipient != null) {
        return invalid('kind 4 con más de un tag p: '
            'un solo destinatario');
      }
      if (tag.length < 2 || tag.length > 3 || !isLowercaseHex(tag[1], 64)) {
        return invalid('tag p de kind 4 debe ser pubkey '
            'hex64 con relay hint opcional');
      }
      if (tag.length == 3 && !_isValidRelayUrl(tag[2])) {
        return invalid('relay hint de p en kind 4 no es ws(s)');
      }
      recipient = tag[1];
    } else if (tag[0] == 'e') {
      previousCount++;
      if (previousCount > 1) {
        return invalid('kind 4 con más de un tag e: '
            'un solo mensaje anterior');
      }
      if (tag.length < 2 || tag.length > 3 || !isLowercaseHex(tag[1], 64)) {
        return invalid('tag e de kind 4 debe ser id '
            'hex64 con relay hint opcional');
      }
      if (tag.length == 3 && !_isValidRelayUrl(tag[2])) {
        return invalid('relay hint de e en kind 4 no es ws(s)');
      }
    } else if (!_routingTags.contains(tag[0])) {
      return invalid('tag ${tag[0]} en kind 4: solo va el '
          'p al destinatario, el e anterior y tags de ruteo');
    }
  }
  if (recipient == null) {
    return invalid('kind 4 sin tag p al destinatario');
  }
  return null;
}
