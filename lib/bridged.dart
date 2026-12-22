/// NIP-48, relay side: events bridged from other
/// protocols with a `proxy` tag.
///
/// The spec shape is `["proxy", id, protocol]`, on any
/// kind. The id belongs to the source object and must be
/// universally unique regardless of protocol; with it a
/// client reconciles bridged duplicates or links back to
/// the original. The relay stores and relays the event
/// as-is: it does not fetch the outside object nor check
/// that it exists (that would mean going out to the
/// network for every EVENT).
///
/// What is validated here is the shape, wherever it
/// appears: at most one tag (the source object is one;
/// two sources would be ambiguous to reconcile), exactly
/// three elements, the protocol as a lowercase token, and
/// the id in the format from the spec's table for the
/// known protocols (`activitypub`/`web`: an http(s) URL;
/// `rss`: an http(s) URL with a guid fragment; `atproto`:
/// an AT URI). The protocol list can be extended, so an
/// unknown one is not rejected for being unknown: its id
/// only has to be non-empty and space-free, the minimum
/// for it to be unique. `proxy` is not a single-letter
/// tag, so it cannot be filtered with `#proxy`
/// (NIP-01/12).
library;

import 'event.dart';

final _protocol = RegExp(r'^[a-z][a-z0-9_-]*$');
final _spaceOrControl = RegExp(r'[\s\x00-\x1f\x7f]');
// Authority of an AT URI: a DID (did:method:id) or a
// handle (domain). No port and no userinfo: the atproto
// spec does not allow them there.
final _did = RegExp(r'^did:[a-z]+:[A-Za-z0-9._:%-]+$');
final _handle = RegExp(
  r'^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?'
  r'(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$',
);

bool _urlWeb(String value, {required bool withFragment}) {
  if (_spaceOrControl.hasMatch(value)) return false;
  final uri = Uri.tryParse(value);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return false;
  }
  // rss: the fragment carries the item's guid; without it
  // the id would point at the whole feed, not at the
  // bridged object, and every item would collide as a
  // duplicate.
  if (withFragment && uri.fragment.isEmpty) return false;
  return true;
}

bool _atUri(String value) {
  if (_spaceOrControl.hasMatch(value) ||
      value.contains('?') ||
      value.contains('#')) {
    return false;
  }
  if (!value.startsWith('at://')) return false;
  // Uri.tryParse rejects the DID's ':' in the authority
  // (it reads it as a port), so it is split by hand:
  // at://authority [/collection[/rkey]].
  final rest = value.substring('at://'.length);
  final parts = rest.split('/');
  if (parts.length > 3 || parts.any((p) => p.isEmpty)) return false;
  final authority = parts.first;
  if (!_did.hasMatch(authority) && !_handle.hasMatch(authority)) {
    return false;
  }
  // Collection (dotted NSID) and rkey without spaces are
  // already covered above; they only must not be empty,
  // which was checked there.
  return true;
}

/// Returns `null` when [event] is well formed under
/// NIP-48, including when it has no `proxy` tag at all
/// (an ordinary Nostr event). Otherwise returns the
/// `invalid:` reason for the relay's `OK` reply: a
/// duplicated `proxy` tag, a tag that is not exactly
/// `["proxy", id, protocol]`, a protocol that is not a
/// lowercase token, or an id that does not match its
/// protocol's format (`activitypub`/`web`: http(s) URL
/// without userinfo; `rss`: same plus a guid fragment;
/// `atproto`: AT URI; anything else: non-empty and
/// space-free).
String? invalidBridgedReason(Event event) {
  if (!event.hasTag('proxy')) return null;
  var seen = 0;
  for (final t in event.tags) {
    if (t.isEmpty || t[0] != 'proxy') continue;
    seen++;
    if (seen > 1) {
      return 'invalid: tag proxy duplicado, el objeto de '
          'origen es uno (NIP-48)';
    }
    if (t.length != 3) {
      return 'invalid: tag proxy debe ser '
          '["proxy", <id>, <protocol>] (NIP-48)';
    }
    final id = t[1];
    final protocol = t[2];
    if (!_protocol.hasMatch(protocol)) {
      return 'invalid: protocolo proxy "$protocol" no es '
          'un token en minúscula (NIP-48)';
    }
    final ok = switch (protocol) {
      'activitypub' || 'web' => _urlWeb(id, withFragment: false),
      'rss' => _urlWeb(id, withFragment: true),
      'atproto' => _atUri(id),
      _ => id.isNotEmpty && !_spaceOrControl.hasMatch(id),
    };
    if (!ok) {
      return 'invalid: id proxy "$id" no tiene el formato '
          'de $protocol (NIP-48)';
    }
  }
  return null;
}
