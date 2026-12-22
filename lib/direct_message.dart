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

import 'event.dart';
import 'hex.dart';
import 'relay_url.dart';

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

/// Whether [value] contains whitespace, with exactly the
/// character set of the RegExp `\s` this replaces (the
/// ECMAScript set, as in profile.dart). The old hint check
/// built a fresh `RegExp(r'\s')` plus a `Uri.tryParse` per
/// `p`/`e` hint; with the payload scan below, a kind 4 with
/// one hint went from ~6.4 us to ~0.4 us of validation, AOT
/// (external bench, which sweeps old against new
/// over 147,258 cases including the whole BMP inside a
/// hint).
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
/// anywhere (the whitespace ban is NIP-04's own; the shared
/// scan alone would let `Uri.tryParse` accept a space in
/// the path, as contacts and gift wrap do).
bool _isValidRelayUrl(String value) =>
    !_hasWhitespace(value) && isValidRelayUrl(value);

/// Value of a base64 character, or -1 outside the alphabet.
int _base64Value(int c) {
  if (c >= 0x41 && c <= 0x5a) return c - 0x41; // A-Z
  if (c >= 0x61 && c <= 0x7a) return c - 0x61 + 26; // a-z
  if (c >= 0x30 && c <= 0x39) return c - 0x30 + 52; // 0-9
  if (c == 0x2b) return 62; // +
  if (c == 0x2f) return 63; // /
  return -1;
}

/// Raw byte length if `s[start..end]` is canonical base64
/// (exactly what `base64.encode` writes: length a multiple
/// of 4, alphabet characters only, at most two trailing
/// `=` and the bits padding discards equal to zero), else
/// -1.
int _canonicalRawLength(String s, int start, int end) {
  final length = end - start;
  if (length & 3 != 0) return -1;
  if (length == 0) return 0;
  var pad = 0;
  if (s.codeUnitAt(end - 1) == 0x3d) {
    pad = s.codeUnitAt(end - 2) == 0x3d ? 2 : 1;
  }
  final dataEnd = end - pad;
  for (var i = start; i < dataEnd; i++) {
    final c = s.codeUnitAt(i);
    final ok =
        (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a) ||
        (c >= 0x30 && c <= 0x39) ||
        c == 0x2b ||
        c == 0x2f;
    if (!ok) return -1;
  }
  if (pad == 1 && _base64Value(s.codeUnitAt(dataEnd - 1)) & 3 != 0) {
    return -1;
  }
  if (pad == 2 && _base64Value(s.codeUnitAt(dataEnd - 1)) & 15 != 0) {
    return -1;
  }
  return (length >> 2) * 3 - pad;
}

/// NIP-04 shape: `<base64 ciphertext>?iv=<base64 16-byte iv>`,
/// canonical base64 and ciphertext a multiple of the AES
/// block size (16).
///
/// Scanned in place instead of `split('?iv=')` plus decoding
/// and re-encoding both parts for comparison: a 128-byte
/// ciphertext with one hint went from ~9.7 us to ~0.64 us
/// of validation, 512 bytes with two hints from ~32.6 to
/// ~3.9 us and 2048 bytes from ~59 to ~7.9 us, AOT
/// (external bench). A valid payload always ends
/// with `?iv=` plus the 24-char canonical base64 of the
/// 16-byte iv, and the ciphertext part is a multiple of 4
/// chars, so the separator sits at a fixed offset from the
/// end and no search is needed (`indexOf('?iv=')` alone
/// cost more than the alphabet scan on large payloads). A
/// second `?iv=` earlier in the string fails the ciphertext
/// alphabet scan (`?` is not base64), exactly as `split`
/// rejected it.
bool _isValidNip04Payload(String payload) {
  final length = payload.length;
  if (length < 52 || length & 3 != 0) return false;
  final sep = length - 28;
  if (payload.codeUnitAt(sep) != 0x3f || // ?
      payload.codeUnitAt(sep + 1) != 0x69 || // i
      payload.codeUnitAt(sep + 2) != 0x76 || // v
      payload.codeUnitAt(sep + 3) != 0x3d) {
    // =
    return false;
  }
  final ciphertext = _canonicalRawLength(payload, 0, sep);
  if (ciphertext < 16 || ciphertext % 16 != 0) return false;
  return _canonicalRawLength(payload, sep + 4, length) == 16;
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
    return invalid(
      'kind 4 sin payload NIP-04 válido en content '
      '(<base64 cifrado>?iv=<base64 iv>)',
    );
  }
  String? recipient;
  var previousCount = 0;
  for (final tag in event.tags) {
    if (tag.isEmpty) return invalid('tag vacío en kind 4');
    if (tag[0] == 'p') {
      if (recipient != null) {
        return invalid(
          'kind 4 con más de un tag p: '
          'un solo destinatario',
        );
      }
      if (tag.length < 2 || tag.length > 3 || !isLowercaseHex(tag[1], 64)) {
        return invalid(
          'tag p de kind 4 debe ser pubkey '
          'hex64 con relay hint opcional',
        );
      }
      if (tag.length == 3 && !_isValidRelayUrl(tag[2])) {
        return invalid('relay hint de p en kind 4 no es ws(s)');
      }
      recipient = tag[1];
    } else if (tag[0] == 'e') {
      previousCount++;
      if (previousCount > 1) {
        return invalid(
          'kind 4 con más de un tag e: '
          'un solo mensaje anterior',
        );
      }
      if (tag.length < 2 || tag.length > 3 || !isLowercaseHex(tag[1], 64)) {
        return invalid(
          'tag e de kind 4 debe ser id '
          'hex64 con relay hint opcional',
        );
      }
      if (tag.length == 3 && !_isValidRelayUrl(tag[2])) {
        return invalid('relay hint de e en kind 4 no es ws(s)');
      }
    } else if (!_routingTags.contains(tag[0])) {
      return invalid(
        'tag ${tag[0]} en kind 4: solo va el '
        'p al destinatario, el e anterior y tags de ruteo',
      );
    }
  }
  if (recipient == null) {
    return invalid('kind 4 sin tag p al destinatario');
  }
  return null;
}
