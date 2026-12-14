/// NIP-62 Request to Vanish: kind 62 con tags `relay`. Aplica a
/// este relay si trae `ALL_RELAYS` o nuestra URL pública.
library;

import 'evento.dart';

List<String> relaysVanish(Evento e) => [
      for (final t in e.tags)
        if (t.length >= 2 && t[0] == 'relay') t[1],
    ];

String _normalizar(String url) =>
    url.trim().toLowerCase().replaceAll(RegExp(r'/+$'), '');

bool vanishAplica(Evento e, String? urlPublica) {
  final relays = relaysVanish(e);
  if (relays.contains('ALL_RELAYS')) return true;
  if (urlPublica == null) return false;
  final propia = _normalizar(urlPublica);
  return relays.any((r) => _normalizar(r) == propia);
}
