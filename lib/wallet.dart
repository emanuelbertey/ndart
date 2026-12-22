/// NIP-47, relay side: Nostr Wallet Connect (NWC).
///
/// A wallet client and a wallet service talk through the
/// relay with end-to-end encrypted events: the relay is not
/// the wallet, holds nobody's connection key, and decrypts
/// neither requests nor responses.
///
/// Kinds in the current core of the spec:
/// - 13194 info (replaceable, public): capabilities in
///   `content`, separated by single spaces, plus
///   `encryption` (`nip44_v2`/`nip04`) and `extensions`
///   (`02 03 ...`) tags. The legacy `notifications` tag from
///   the earlier spec is also accepted, so old services do
///   not break.
/// - 23194 request and 23195 response (ephemeral): a single
///   `p` tag to the recipient, the response with a single
///   `e` tag to its request, an optional single-scheme
///   `encryption` tag (on a request, no tag means NIP-04, as
///   the spec mandates for compatibility; on a response,
///   which is encrypted with the requested scheme and does
///   not always declare it, no tag accepts either scheme),
///   and `content` shaped like that scheme: a NIP-44 v2
///   payload or the NIP-04 form with an `iv` parameter,
///   validated without decrypting.
/// - 23196/23197 extension/legacy notifications (NIP-04 and
///   NIP-44 respectively): the same private treatment, so
///   they are never broadcast to any subscriber.
///
/// Privacy, as in NIP-46: requests, responses and
/// notifications are diffused live only to their
/// authenticated recipient (NIP-42), asking for them
/// without auth is auth-required and, being ephemeral, they
/// are not stored (a later REQ is empty, COUNT is 0). Who
/// asks which wallet to pay, and when, is sensitive metadata
/// even though the content is encrypted. Publishing needs
/// no auth: the connection key is disposable by design and
/// requiring it would only break clients.
library;

import 'event.dart';
import 'hex.dart';
import 'nip44.dart';
import 'relay_url.dart';

/// Kind 13194: public, replaceable wallet-service info
/// (capabilities, encryption schemes, extensions).
const kindInfoWallet = 13194;

/// Kind 23194: ephemeral, encrypted wallet request.
const kindRequestWallet = 23194;

/// Kind 23195: ephemeral, encrypted wallet response.
const kindResponseWallet = 23195;

/// Kind 23196: ephemeral wallet notification, NIP-04 form.
const kindNotificationWalletNip04 = 23196;

/// Kind 23197: ephemeral wallet notification, NIP-44 form.
const kindNotificationWalletNip44 = 23197;

/// The private, ephemeral NIP-47 kinds (not the public info
/// kind): requests, responses and notifications, diffused
/// only to their authenticated recipient and never stored.
const kindsPrivateWallet = {
  kindRequestWallet,
  kindResponseWallet,
  kindNotificationWalletNip04,
  kindNotificationWalletNip44,
};

/// Whether [kind] is any NIP-47 kind, info included.
bool isWallet(int kind) =>
    kind == kindInfoWallet || kindsPrivateWallet.contains(kind);

/// Whether [kind] is a private NIP-47 kind (request,
/// response or notification), as opposed to public info.
bool isPrivateWallet(int kind) => kindsPrivateWallet.contains(kind);

/// Whether a filter explicitly asks for private wallet
/// kinds. A filter without kinds does not count: a broad
/// REQ is not rejected, diffusion simply hides them.
bool requestsWallet(Iterable<int>? kinds) =>
    kinds != null && kinds.any(isPrivateWallet);

/// The `p`-tag recipient of a private event (already
/// validated), or null when it has none.
String? walletRecipient(Event event) {
  for (final t in event.tags) {
    if (t.length >= 2 && t[0] == 'p') return t[1];
  }
  return null;
}

/// Whether [value] contains whitespace, with exactly the
/// character set of the RegExp `\s` this replaces (the
/// ECMAScript set, as in direct_message.dart).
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
/// anywhere (the whitespace ban is NIP-47's own; the shared
/// scan alone would let `Uri.tryParse` accept a space in
/// the path, as contacts and gift wrap do).
bool _isValidRelayUrl(String value) =>
    !_hasWhitespace(value) && isValidRelayUrl(value);

bool _isScheme(String value) => value == 'nip44_v2' || value == 'nip04';

/// Whether `value[start..end]` is `nip44_v2` or `nip04`.
bool _spanIsScheme(String value, int start, int end) {
  if (end - start == 8) return value.startsWith('nip44_v2', start);
  if (end - start == 5) return value.startsWith('nip04', start);
  return false;
}

/// Whether code unit [c] is in Dart's `trim` set.
bool _isTrimSpace(int c) =>
    c == 0x20 ||
    (c >= 0x09 && c <= 0x0d) ||
    c == 0x85 ||
    c == 0xa0 ||
    c == 0x1680 ||
    (c >= 0x2000 && c <= 0x200a) ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0x202f ||
    c == 0x205f ||
    c == 0x3000 ||
    c == 0xfeff;

/// Whether [value] is empty after `trim`, scanned without
/// copying it (exact `trim` set, as in calendar.dart).
bool _isBlank(String value) {
  for (var i = 0; i < value.length; i++) {
    if (!_isTrimSpace(value.codeUnitAt(i))) return false;
  }
  return true;
}

/// Whether the token at `value[start..end]` has the
/// capability shape `[a-z][a-z0-9_]*`, or with [extension]
/// the two-digit shape `[0-9]{2}`.
bool _tokenShapeOk(String value, int start, int end, bool extension) {
  if (extension) {
    return end - start == 2 &&
        value.codeUnitAt(start) >= 0x30 &&
        value.codeUnitAt(start) <= 0x39 &&
        value.codeUnitAt(start + 1) >= 0x30 &&
        value.codeUnitAt(start + 1) <= 0x39;
  }
  final first = value.codeUnitAt(start);
  if (first < 0x61 || first > 0x7a) return false;
  for (var i = start + 1; i < end; i++) {
    final c = value.codeUnitAt(i);
    final ok =
        (c >= 0x61 && c <= 0x7a) || (c >= 0x30 && c <= 0x39) || c == 0x5f; // _
    if (!ok) return false;
  }
  return true;
}

/// Whether the spans `value[aStart..aEnd]` and
/// `value[bStart..bEnd]` hold the same token.
bool _sameToken(String value, int aStart, int aEnd, int bStart, int bEnd) {
  if (aEnd - aStart != bEnd - bStart) return false;
  for (var i = 0; i < aEnd - aStart; i++) {
    if (value.codeUnitAt(aStart + i) != value.codeUnitAt(bStart + i)) {
      return false;
    }
  }
  return true;
}

/// Tokens separated by single spaces, without repeats, all
/// in the requested shape. Null when well formed. Scanned
/// in place: the old form paid a `trim` copy, a `contains`
/// scan, a `split` into substrings, a `toSet` copy and a
/// RegExp per token. Same precedence: spacing first, then
/// repeats, then the first token out of shape. Above 32
/// tokens the repeat check goes back to a substring set, so
/// a long token list stays linear instead of pairwise.
String? _tokensReason(String value, bool extension, String what) {
  final length = value.length;
  if (length == 0 ||
      _isTrimSpace(value.codeUnitAt(0)) ||
      _isTrimSpace(value.codeUnitAt(length - 1))) {
    return '$what debe ser tokens separados por un espacio';
  }
  // Token spans packed as start<<32|end.
  final spans = <int>[];
  var start = 0;
  for (var i = 0; i <= length; i++) {
    if (i == length || value.codeUnitAt(i) == 0x20) {
      if (i == start) {
        // Two spaces in a row (ends already excluded).
        return '$what debe ser tokens separados por un espacio';
      }
      spans.add((start << 32) | i);
      start = i + 1;
    }
  }
  if (spans.length <= 32) {
    for (var a = 0; a < spans.length; a++) {
      for (var b = a + 1; b < spans.length; b++) {
        if (_sameToken(
          value,
          spans[a] >> 32,
          spans[a] & 0xffffffff,
          spans[b] >> 32,
          spans[b] & 0xffffffff,
        )) {
          return '$what con tokens repetidos';
        }
      }
    }
  } else {
    final seen = <String>{};
    for (final span in spans) {
      if (!seen.add(value.substring(span >> 32, span & 0xffffffff))) {
        return '$what con tokens repetidos';
      }
    }
  }
  for (final span in spans) {
    final tokenStart = span >> 32;
    final tokenEnd = span & 0xffffffff;
    if (!_tokenShapeOk(value, tokenStart, tokenEnd, extension)) {
      return '$what con token inválido: '
          '${value.substring(tokenStart, tokenEnd)}';
    }
  }
  return null;
}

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
/// (exactly what `base64.encode` writes), else -1. Same
/// scan as direct_message.dart.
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

/// NIP-04 form: `<base64 ciphertext>?iv=<base64 16-byte iv>`,
/// canonical base64 and ciphertext a multiple of the AES
/// block size (16). Scanned in place instead of `split`
/// plus decoding and re-encoding both parts (same scan as
/// direct_message.dart: the separator sits at a fixed
/// offset from the end).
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

/// Generic routing tags that may come along.
bool _isRoutingTag(String name) =>
    name == 'expiration' || name == 'nonce' || name == '-';

String? _invalidInfoReason(Event event, String Function(String) invalid) {
  final contentReason = _tokensReason(
    event.content,
    false,
    'content de kind 13194',
  );
  if (contentReason != null) return invalid(contentReason);
  var seen = 0; // bitmask: encryption, extensions, notifications, alt
  for (final tag in event.tags) {
    if (tag.isEmpty) return invalid('tag vacío en kind 13194');
    final name = tag[0];
    if (_isRoutingTag(name)) continue;
    final bit = switch (name) {
      'encryption' => 1,
      'extensions' => 2,
      'notifications' => 4,
      'alt' => 8,
      _ => 0,
    };
    if (bit == 0) {
      return invalid(
        'tag $name en kind 13194: solo encryption, '
        'extensions, notifications (legacy) o alt',
      );
    }
    if (seen & bit != 0) {
      return invalid('kind 13194 con más de un tag $name');
    }
    seen |= bit;
    if (tag.length != 2) {
      return invalid('tag $name de kind 13194 lleva un solo valor');
    }
    if (name == 'alt') {
      if (_isBlank(tag[1])) {
        return invalid('tag alt de kind 13194 vacío');
      }
      continue;
    }
    final reason = _tokensReason(
      tag[1],
      name == 'extensions',
      'tag $name de kind 13194',
    );
    if (reason != null) return invalid(reason);
    if (name == 'encryption') {
      // Tokens already known single-space separated.
      final value = tag[1];
      var start = 0;
      for (var i = 0; i <= value.length; i++) {
        if (i == value.length || value.codeUnitAt(i) == 0x20) {
          if (!_spanIsScheme(value, start, i)) {
            return invalid(
              'esquema de cifrado desconocido en kind '
              '13194: ${value.substring(start, i)} '
              '(vale nip44_v2 o nip04)',
            );
          }
          start = i + 1;
        }
      }
    }
  }
  return null;
}

String? _invalidPrivateReason(Event event, String Function(String) invalid) {
  final kind = event.kind;
  String? recipient;
  String? scheme;
  var requests = 0; // e tags (response only)
  var ds = 0; // legacy d tag of a multi-pay response
  for (final tag in event.tags) {
    if (tag.isEmpty) return invalid('tag vacío en kind $kind');
    switch (tag[0]) {
      case 'p':
        if (recipient != null) {
          return invalid(
            'kind $kind con más de un tag p: '
            'un solo destinatario',
          );
        }
        if (tag.length < 2 || tag.length > 3 || !isLowercaseHex(tag[1], 64)) {
          return invalid(
            'tag p de kind $kind debe ser pubkey '
            'hex64 con relay hint opcional',
          );
        }
        if (tag.length == 3 && !_isValidRelayUrl(tag[2])) {
          return invalid('relay hint de p en kind $kind no es ws(s)');
        }
        recipient = tag[1];
      case 'encryption':
        if (scheme != null) {
          return invalid('kind $kind con más de un tag encryption');
        }
        if (tag.length != 2 || !_isScheme(tag[1])) {
          return invalid(
            'tag encryption de kind $kind debe ser '
            'un solo esquema: nip44_v2 o nip04',
          );
        }
        scheme = tag[1];
      case 'e':
        if (kind != kindResponseWallet) {
          return invalid(
            'tag e en kind $kind: solo la respuesta '
            '23195 referencia su pedido',
          );
        }
        requests++;
        if (requests > 1) {
          return invalid(
            'kind 23195 con más de un tag e: '
            'responde a un solo pedido',
          );
        }
        if (tag.length < 2 || tag.length > 4 || !isLowercaseHex(tag[1], 64)) {
          return invalid(
            'tag e de kind 23195 debe ser id hex64 '
            'del pedido, relay hint y pubkey opcionales',
          );
        }
        if (tag.length >= 3 && tag[2].isNotEmpty && !_isValidRelayUrl(tag[2])) {
          return invalid('relay hint de e en kind 23195 no es ws(s)');
        }
        if (tag.length == 4 && !isLowercaseHex(tag[3], 64)) {
          return invalid('pubkey del tag e en kind 23195 no es hex64');
        }
      case 'd':
        // Legacy multi-pay: the response differed by d.
        if (kind != kindResponseWallet) {
          return invalid('tag d en kind $kind: solo en la respuesta');
        }
        ds++;
        if (ds > 1 || tag.length != 2 || tag[1].isEmpty) {
          return invalid('tag d de kind 23195 debe ser único y no vacío');
        }
      default:
        if (!_isRoutingTag(tag[0])) {
          return invalid(
            'tag ${tag[0]} en kind $kind: solo va el '
            'p al destinatario, encryption y tags de ruteo',
          );
        }
    }
  }
  if (recipient == null) {
    return invalid('kind $kind sin tag p al destinatario');
  }
  if (recipient == event.pubkey) {
    return invalid('kind $kind p-tagueado a su propio autor');
  }
  if (kind == kindResponseWallet && requests == 0) {
    return invalid('kind 23195 sin tag e al pedido que responde');
  }
  // Effective scheme: the declared one, or the one the
  // notification kind fixes, or NIP-04 with no tag
  // (compatibility).
  final effective =
      scheme ??
      switch (kind) {
        kindNotificationWalletNip44 => 'nip44_v2',
        _ => 'nip04',
      };
  if (kind == kindNotificationWalletNip04 && effective != 'nip04') {
    return invalid(
      'kind 23196 es notificación NIP-04; '
      'para NIP-44 va kind 23197',
    );
  }
  if (kind == kindNotificationWalletNip44 && effective != 'nip44_v2') {
    return invalid(
      'kind 23197 es notificación NIP-44; '
      'para NIP-04 va kind 23196',
    );
  }
  // Response without a tag: it is encrypted with the scheme
  // the client requested and does not always declare it;
  // either scheme goes.
  final shapeOk = kind == kindResponseWallet && scheme == null
      ? isValidNip44Payload(event.content) ||
            _isValidNip04Payload(event.content)
      : effective == 'nip44_v2'
      ? isValidNip44Payload(event.content)
      : _isValidNip04Payload(event.content);
  if (!shapeOk) {
    return invalid('kind $kind sin payload $effective válido en content');
  }
  return null;
}

/// Validation scans in place (token spans, canonical
/// base64, shared relay-URL scan) instead of `trim`/`split`/
/// `toSet`/RegExp per token, `Uri.tryParse` plus a fresh
/// whitespace RegExp per hint, and decoding plus
/// re-encoding the NIP-04 payload: a full info event went
/// from ~8.7 us to ~1.8 us, a 128-byte NIP-04 request with
/// hint from ~6.3 to ~0.67 us and a 512-byte one from
/// ~13.1 to ~1.4 us, AOT (external bench,
/// which sweeps old against new over 257,297 cases
/// including the whole BMP inside a hint and as `alt`).
///
/// Why [event] is not a well-formed NIP-47 event, or null
/// when it is not NIP-47 at all or is well formed. Shape
/// only: encrypted payloads are checked for form, never
/// decrypted.
String? invalidWalletReason(Event event) {
  if (!isWallet(event.kind)) return null;
  String invalid(String detail) => 'invalid: $detail (NIP-47)';
  return event.kind == kindInfoWallet
      ? _invalidInfoReason(event, invalid)
      : _invalidPrivateReason(event, invalid);
}
