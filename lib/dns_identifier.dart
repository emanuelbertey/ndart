/// NIP-05, relay side: DNS identifier in profile metadata.
///
/// In kind 0 the `nip05` field carries an email-like
/// identifier, `<local-part>@<domain>`: the client requests
/// `https://<domain>/.well-known/nostr.json?name=<local-part>`
/// and checks that `names[local-part]` is the event's pubkey.
/// That check is the client's, against the user's domain; the
/// relay downloads nothing (fetching a URL sent by an event
/// would be SSRF) and cannot attest identity.
///
/// Only the shape is validated here, so what gets stored is
/// an identifier a client can resolve: exactly one `@`,
/// local-part using only `a-z0-9-_.` (a MUST in the spec; so
/// uppercase in the local-part is rejected, not normalized:
/// a signed event is never rewritten), no leading, trailing
/// or double dot, and a real hostname as domain
/// (alphanumeric labels with inner hyphens, at least two,
/// non-numeric TLD; uppercase is fine, DNS is
/// case-insensitive). No port or path: the spec builds the
/// URL from the domain as-is. `_@domain` is the root
/// identifier and is accepted.
///
/// An empty `nip05` is accepted: that is how clients remove
/// the identifier when editing a profile, just like an empty
/// `picture` in NIP-24. The same shape is required in the
/// metadata-like `content` of the kind 31990 handler card
/// (NIP-89), which reuses [isValidNip05Identifier].
library;

import 'event.dart';
import 'limits.dart';

final _localPart = RegExp(r'^[a-z0-9._-]+$');
final _label = RegExp(r'^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?$');
final _digitsOnly = RegExp(r'^\d+$');

/// True when [value] is a well-formed NIP-05 identifier: a
/// `<local-part>@<domain>` a client can resolve.
bool isValidNip05Identifier(String value) {
  final parts = value.split('@');
  if (parts.length != 2) return false;
  final local = parts[0];
  final domain = parts[1];
  if (local.isEmpty || local.length > 64) return false;
  if (!_localPart.hasMatch(local)) return false;
  if (local.startsWith('.') || local.endsWith('.')) return false;
  if (local.contains('..')) return false;
  if (domain.isEmpty || domain.length > 253) return false;
  final labels = domain.split('.');
  if (labels.length < 2) return false;
  for (final label in labels) {
    if (label.isEmpty || label.length > 63) return false;
    if (!_label.hasMatch(label)) return false;
  }
  // A one-letter or all-numeric TLD is not a public domain:
  // it would be an IP or an internal name, not a DNS id.
  final tld = labels.last;
  if (tld.length < 2 || _digitsOnly.hasMatch(tld)) return false;
  return true;
}

/// Null when the event is well formed per NIP-05. Only kind
/// 0 is inspected; when `content` is not a JSON object,
/// NIP-24 (profile.dart) rejects it, so the error is not
/// duplicated here. Otherwise returns the rejection reason
/// the relay sends back to the publisher.
String? invalidDnsIdentifierReason(Event event) {
  if (event.kind != 0) return null;
  // Without the key in the text there is nothing to parse:
  // most kind 0 events do not carry it, and profile.dart
  // already parses the content.
  if (!event.content.contains('"nip05"')) return null;
  Object? data;
  try {
    data = boundedJsonDecode(event.content);
  } catch (_) {
    return null;
  }
  if (data is! Map<String, dynamic>) return null;
  final value = data['nip05'];
  if (value == null) return null;
  if (value is! String) {
    return 'invalid: campo nip05 de metadata kind 0 debe '
        'ser string (NIP-05)';
  }
  if (value.isEmpty) return null;
  if (!isValidNip05Identifier(value)) {
    return 'invalid: nip05 no es un identificador DNS '
        '<local-part>@<domain> válido, local-part solo '
        'a-z0-9-_. (NIP-05)';
  }
  return null;
}
