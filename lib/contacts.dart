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
import 'relay_url.dart';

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
    if (t.length >= 3 && t[2].isNotEmpty && !isValidRelayUrl(t[2])) {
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
  final content =
      _isTrimSpace(raw.codeUnitAt(0)) ||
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
    if (key is! String || !isValidRelayUrl(key) || value is! Map) {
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
