/// NIP-65 relay list, relay side: replaceable kind 10002
/// with `r` tags holding a ws(s) URL and an optional
/// read/write marker (no marker means both). Replacement
/// per author is already handled by NIP-01/SQLite; here
/// only the shape is validated: at least one relay, a
/// ws/wss URL with a host and no credentials, a known
/// marker, and no repeated relay (the comparison
/// normalizes scheme/host to lowercase and the trailing
/// slash). Which relays to publish to or read from is
/// client routing; the relay's own publication is
/// governed by [publication] auto_push in relay.toml
/// (relay_publication.dart).
library;

import 'event.dart';

/// A valid ws(s) relay URL in its normalized form for
/// duplicate comparison; null if it is not a sound relay
/// URL.
String? urlRelayNormalized(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      (uri.scheme != 'ws' && uri.scheme != 'wss') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      value.contains(RegExp(r'\s'))) {
    return null;
  }
  var path = uri.path;
  if (path == '/') path = '';
  final port = uri.hasPort ? ':${uri.port}' : '';
  final query = uri.hasQuery ? '?${uri.query}' : '';
  return '${uri.scheme}://${uri.host.toLowerCase()}$port$path$query';
}

/// Null if it is not kind 10002 or if it is well formed;
/// otherwise the rejection reason.
String? invalidRelayListReason(Event event) {
  if (event.kind != 10002) return null;
  if (event.content.isNotEmpty) {
    return 'invalid: content de lista de relays debe ir vacío (NIP-65)';
  }
  final seen = <String>{};
  var relays = 0;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'r') continue;
    relays++;
    if (t.length < 2 || t.length > 3) {
      return 'invalid: tag r debe ser [r, url, read|write?] (NIP-65)';
    }
    final normalized = urlRelayNormalized(t[1]);
    if (normalized == null) {
      return 'invalid: tag r no es URL de relay ws(s) (NIP-65)';
    }
    if (t.length == 3 && t[2] != 'read' && t[2] != 'write') {
      return 'invalid: marcador de relay debe ser read o write (NIP-65)';
    }
    if (!seen.add(normalized)) {
      return 'invalid: relay repetido en lista (NIP-65)';
    }
  }
  if (relays == 0) {
    return 'invalid: lista de relays sin tags r (NIP-65)';
  }
  return null;
}
