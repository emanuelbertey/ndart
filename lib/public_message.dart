/// NIP-A4, relay side: public messages, kind 24. Plain
/// text in `content` for one or more recipients in `p`
/// tags (with an optional ws(s) relay hint). There are
/// no threads: `e` tags are forbidden by the spec,
/// because a kind 24 does not reply to another event;
/// quoting uses a `q` tag (NIP-18, validated in
/// repost.dart wherever it appears) and expiration uses
/// NIP-40, which the spec recommends. It is truly
/// public: anyone can read it, with no expectation of
/// privacy, and it must not be confused with the kind 14
/// rumor of NIP-17 DMs (this one is signed and in the
/// open).
///
/// Which relays to send it to (the recipient's inbox,
/// the author's outbox) is client routing: that is
/// NIP-65, not implemented here by Emanuel's express
/// order; the relay only validates the shape, stores
/// and broadcasts, and serves by `#p` for the
/// notifications screen. Unknown tags pass through.
library;

import 'event.dart';
import 'hex.dart';

String _invalid(String detail) => 'invalid: $detail (NIP-A4)';

bool _isRelayHint(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'ws' || uri.scheme == 'wss') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;
}

/// Returns null when [event] is not kind 24 or is well
/// formed; otherwise a human-readable `invalid: ...`
/// reason (NIP-A4). A well-formed kind 24 has non-empty
/// plain text in `content`, at least one `p` tag naming
/// a distinct recipient by lowercase hex64 pubkey (with
/// an optional ws/wss relay hint), and no `e` tag.
String? invalidPublicMessageReason(Event event) {
  if (event.kind != 24) return null;

  if (event.content.trim().isEmpty) {
    return _invalid('mensaje kind 24 sin texto en content');
  }

  final recipients = <String>{};
  for (final tag in event.tags) {
    if (tag.isEmpty) continue;
    // No threads: an e tag would turn the standalone
    // notice into a reply, exactly what the spec forbids.
    if (tag[0] == 'e') {
      return _invalid(
        'kind 24 no lleva tag e: no hay '
        'hilos ni respuestas, citar va con q',
      );
    }
    if (tag[0] != 'p') continue;
    if (tag.length < 2 || tag.length > 3) {
      return _invalid(
        'tag p debe ser ["p", <pubkey>, '
        '<relay hint?>]',
      );
    }
    if (!isLowercaseHex(tag[1], 64)) {
      return _invalid(
        'destinatario p debe ser pubkey '
        'hex64 en minúscula',
      );
    }
    if (!recipients.add(tag[1])) {
      return _invalid('destinatario p repetido');
    }
    if (tag.length == 3 && !_isRelayHint(tag[2])) {
      return _invalid(
        'relay hint de p no es una URL '
        'ws(s) válida',
      );
    }
  }
  if (recipients.isEmpty) {
    return _invalid(
      'mensaje kind 24 sin destinatarios: '
      'exige al menos un tag p',
    );
  }
  return null;
}
