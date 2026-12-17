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
import 'limits.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

bool _isRelayUrl(String text) {
  final uri = Uri.tryParse(text);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty;
}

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
    if (t.length < 2 || !_hex64.hasMatch(t[1])) {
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
  final content = event.content.trim();
  if (content.isEmpty) return null;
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
