/// NIP-65 lista de relays, parte relay: kind 10002 reemplazable
/// con tags `r` de URL ws(s) y marcador opcional read/write
/// (sin marcador = ambos). El reemplazo por autor ya lo
/// resuelve NIP-01/SQLite; acá solo se valida la forma: al
/// menos un relay, URL ws/wss con host y sin credenciales,
/// marcador conocido y ningún relay repetido (la comparación
/// normaliza esquema/host a minúsculas y la barra final).
/// A qué relays publicar o leer es ruteo del cliente; la
/// publicación propia del relay se gobierna con
/// [publication] auto_push en relay.toml (publicacion_relay.dart).
///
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
/// (publicacion_relay.dart).
library;

import 'evento.dart';

/// URL de relay ws(s) válida y su forma normalizada para
/// comparar duplicados; null si no es una URL de relay sana.
///
/// A valid ws(s) relay URL in its normalized form for
/// duplicate comparison; null if it is not a sound relay
/// URL.
String? urlRelayNormalizada(String valor) {
  final uri = Uri.tryParse(valor);
  if (uri == null ||
      (uri.scheme != 'ws' && uri.scheme != 'wss') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      valor.contains(RegExp(r'\s'))) {
    return null;
  }
  var camino = uri.path;
  if (camino == '/') camino = '';
  final puerto = uri.hasPort ? ':${uri.port}' : '';
  final query = uri.hasQuery ? '?${uri.query}' : '';
  return '${uri.scheme}://${uri.host.toLowerCase()}$puerto$camino$query';
}

/// null si no es kind 10002 o si está bien formado; motivo de
/// rechazo si no.
///
/// Null if it is not kind 10002 or if it is well formed;
/// otherwise the rejection reason.
String? motivoListaRelaysInvalida(Evento evento) {
  if (evento.kind != 10002) return null;
  if (evento.content.isNotEmpty) {
    return 'invalid: content de lista de relays debe ir vacío (NIP-65)';
  }
  final vistos = <String>{};
  var relays = 0;
  for (final t in evento.tags) {
    if (t.isEmpty || t[0] != 'r') continue;
    relays++;
    if (t.length < 2 || t.length > 3) {
      return 'invalid: tag r debe ser [r, url, read|write?] (NIP-65)';
    }
    final normalizada = urlRelayNormalizada(t[1]);
    if (normalizada == null) {
      return 'invalid: tag r no es URL de relay ws(s) (NIP-65)';
    }
    if (t.length == 3 && t[2] != 'read' && t[2] != 'write') {
      return 'invalid: marcador de relay debe ser read o write (NIP-65)';
    }
    if (!vistos.add(normalizada)) {
      return 'invalid: relay repetido en lista (NIP-65)';
    }
  }
  if (relays == 0) {
    return 'invalid: lista de relays sin tags r (NIP-65)';
  }
  return null;
}
