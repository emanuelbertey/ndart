/// NIP-02 follow list, relay side: kind 3 is replaceable
/// (only the latest per author is kept, NIP-01) with one
/// `["p", &lt;pubkey hex64>, &lt;optional ws/wss relay hint>,
/// &lt;optional petname>]` tag per followed account and no
/// repeated pubkeys. The legacy `content` is empty or a JSON
/// object mapping relay URLs to `{"read": bool, "write":
/// bool}`; anything else is not a contact list. Tags that
/// belong to other NIPs (for example `-` from NIP-70 or
/// `expiration` from NIP-40) are not rejected here: their own
/// modules validate them. The relay stores, broadcasts and
/// filters by `#p`, so a client builds its feed with a REQ
/// whose authors come from the list.
library;

import 'event.dart';
import 'hex.dart';
import 'limits.dart';

/// Whether [text] is a ws/wss URL with a host. The common
/// shape (lowercase scheme, plain host, optional digit
/// port, printable ASCII path) is accepted by scanning:
/// `Uri.tryParse` per `p` tag cost ~0.35 us and the hex64
/// RegExp ~1.4 us, so a 100-follow list paid ~156 us here
/// against ~19 us scanned, AOT, alternating rounds
/// (.tmp/bench_contacts1628.dart, which also sweeps old
/// against new over 40k hint/content shapes). Anything
/// outside the common shape falls back to `Uri.tryParse`,
/// so acceptance is unchanged.
bool _isRelayUrl(String text) {
  var i = 0;
  if (text.startsWith('wss://')) {
    i = 6;
  } else if (text.startsWith('ws://')) {
    i = 5;
  } else {
    return _isRelayUrlSlow(text);
  }
  final start = i;
  var colonPos = -1;
  var portDigits = 0;
  for (; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (c == 0x2f || c == 0x3f || c == 0x23) break; // / ? #
    if (c == 0x3a) {
      // :
      if (colonPos != -1) return _isRelayUrlSlow(text);
      colonPos = i;
      continue;
    }
    if (colonPos != -1) {
      if (c < 0x30 || c > 0x39) return _isRelayUrlSlow(text);
      if (++portDigits > 5) return _isRelayUrlSlow(text);
      continue;
    }
    final hostChar = (c >= 0x30 && c <= 0x39) ||
        (c >= 0x41 && c <= 0x5a) ||
        (c >= 0x61 && c <= 0x7a) ||
        c == 0x2d || // -
        c == 0x2e || // .
        c == 0x5f; // _
    if (!hostChar) return _isRelayUrlSlow(text);
  }
  final hostEnd = colonPos != -1 ? colonPos : i;
  if (hostEnd == start) return _isRelayUrlSlow(text);
  if (colonPos != -1) {
    if (portDigits == 0) return _isRelayUrlSlow(text);
    var port = 0;
    for (var j = colonPos + 1; j < i; j++) {
      port = port * 10 + (text.codeUnitAt(j) - 0x30);
    }
    if (port > 65535) return _isRelayUrlSlow(text);
  }
  for (var j = i; j < text.length; j++) {
    final c = text.codeUnitAt(j);
    if (c < 0x21 || c > 0x7e) return _isRelayUrlSlow(text);
    if (c == 0x25 || // %
        c == 0x5c || // backslash
        c == 0x5e || // ^
        c == 0x60 || // `
        c == 0x7b || // {
        c == 0x7d || // }
        c == 0x7c || // |
        c == 0x3c || // <
        c == 0x3e || // >
        c == 0x22 || // "
        c == 0x5b || // [
        c == 0x5d) {
      // ]
      return _isRelayUrlSlow(text);
    }
  }
  return true;
}

bool _isRelayUrlSlow(String text) {
  final uri = Uri.tryParse(text);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

/// Whether [c] is whitespace `String.trim` removes (Unicode
/// White_Space plus the BOM, same set comment.dart scans).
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

/// Returns null when [event] is not kind 3 or is well
/// formed; otherwise a rejection reason. A kind 3 event is
/// rejected when a `p` tag does not carry a 64-character
/// lowercase hex pubkey, when a pubkey is repeated, when a
/// relay hint is present but is not a ws/wss URL, or when
/// `content` is neither empty nor a JSON object mapping
/// ws/wss relay URLs to objects whose only fields are the
/// booleans `read` and `write`.
String? invalidContactsReason(Event event) {
  if (event.kind != 3) return null;
  final seen = <String>{};
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'p') continue;
    if (t.length < 2 || !isLowercaseHex(t[1], 64)) {
      return 'invalid: tag p de lista de seguidos no es pubkey '
          'hex64 (NIP-02)';
    }
    if (!seen.add(t[1])) {
      return 'invalid: pubkey repetida en lista de seguidos (NIP-02)';
    }
    if (t.length >= 3 && t[2].isNotEmpty && !_isRelayUrl(t[2])) {
      return 'invalid: relay hint de tag p no es URL ws/wss (NIP-02)';
    }
  }
  // Blank content (the common case) is scanned, not copied
  // by trim(); content with no edge whitespace decodes as
  // it stands, and only edge whitespace pays the trim copy
  // the JSON decoder would not accept itself (NBSP, BOM).
  final raw = event.content;
  var blank = true;
  for (var i = 0; i < raw.length; i++) {
    if (!_isTrimSpace(raw.codeUnitAt(i))) {
      blank = false;
      break;
    }
  }
  if (blank) return null;
  final content = _isTrimSpace(raw.codeUnitAt(0)) ||
          _isTrimSpace(raw.codeUnitAt(raw.length - 1))
      ? raw.trim()
      : raw;
  Object? decoded;
  try {
    decoded = boundedJsonDecode(content);
  } on FormatException {
    return 'invalid: content de kind 3 no es vacío ni JSON de '
        'relays (NIP-02)';
  }
  if (decoded is! Map) {
    return 'invalid: content de kind 3 no es objeto JSON de '
        'relays (NIP-02)';
  }
  for (final entry in decoded.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String || !_isRelayUrl(key) || value is! Map) {
      return 'invalid: content de kind 3 con relay o valor '
          'inválido (NIP-02)';
    }
    for (final field in value.entries) {
      if ((field.key != 'read' && field.key != 'write') ||
          field.value is! bool) {
        return 'invalid: content de kind 3 solo admite '
            'read/write booleanos por relay (NIP-02)';
      }
    }
  }
  return null;
}
