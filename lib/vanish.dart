/// NIP-62 Request to Vanish: a kind 62 event with `relay` tags.
/// It applies to this relay when it carries `ALL_RELAYS` or this
/// relay's own public URL. This library only reads the request
/// and decides whether it applies here; deleting the author's
/// events and keeping the tombstone that stops older events from
/// coming back happens in the store and management layers.
library;

import 'event.dart';

/// The relays named by the request's `relay` tags, in tag order.
/// Each value is either a relay URL or the special `ALL_RELAYS`.
/// Tags with no value are skipped.
List<String> relaysVanish(Event event) => [
      for (final t in event.tags)
        if (t.length >= 2 && t[0] == 'relay') t[1],
    ];

String _normalize(String url) =>
    url.trim().toLowerCase().replaceAll(RegExp(r'/+$'), '');

/// Whether the vanish request applies to this relay. It does
/// when a `relay` tag says `ALL_RELAYS`, or when one names
/// [publicUrl] (this relay's public URL). URL comparison
/// ignores letter case, surrounding spaces and trailing
/// slashes. With no public URL known, only `ALL_RELAYS`
/// applies.
bool vanishApplies(Event event, String? publicUrl) {
  final relays = relaysVanish(event);
  if (relays.contains('ALL_RELAYS')) return true;
  if (publicUrl == null) return false;
  final own = _normalize(publicUrl);
  return relays.any((r) => _normalize(r) == own);
}
