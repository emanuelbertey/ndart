/// NIP-62 Request to Vanish: kind 62 con tags `relay`. Aplica a
/// este relay si trae `ALL_RELAYS` o nuestra URL pública.
///
/// NIP-62 Request to Vanish: a kind 62 event with `relay` tags.
/// It applies to this relay when it carries `ALL_RELAYS` or this
/// relay's own public URL. This library only reads the request
/// and decides whether it applies here; deleting the author's
/// events and keeping the tombstone that stops older events from
/// coming back happens in the store and management layers.
library;

import 'evento.dart';

/// Los relays nombrados por los tags `relay` del pedido.
///
/// The relays named by the request's `relay` tags, in tag order.
/// Each value is either a relay URL or the special `ALL_RELAYS`.
/// Tags with no value are skipped.
List<String> relaysVanish(Evento e) => [
      for (final t in e.tags)
        if (t.length >= 2 && t[0] == 'relay') t[1],
    ];

String _normalizar(String url) =>
    url.trim().toLowerCase().replaceAll(RegExp(r'/+$'), '');

/// Si el pedido de vanish aplica a este relay.
///
/// Whether the vanish request applies to this relay. It does
/// when a `relay` tag says `ALL_RELAYS`, or when one names
/// [urlPublica] (this relay's public URL). URL comparison
/// ignores letter case, surrounding spaces and trailing
/// slashes. With no public URL known, only `ALL_RELAYS`
/// applies.
bool vanishApplies(Evento e, String? urlPublica) {
  final relays = relaysVanish(e);
  if (relays.contains('ALL_RELAYS')) return true;
  if (urlPublica == null) return false;
  final propia = _normalizar(urlPublica);
  return relays.any((r) => _normalizar(r) == propia);
}
