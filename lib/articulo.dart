/// NIP-23 artículos largos, parte relay: kind 30023 direccionable
/// en Markdown con tag `d` (identidad editable), metadata opcional
/// `title`/`summary`/`image`/`published_at` y temas `t`. Kind
/// 30024 es el borrador deprecado (mismo formato, contenido
/// cifrado por el cliente; NIP-37 es el camino preferido hoy).
/// El reemplazo por autor+kind+`d` y los filtros `#d`/`#t` ya los
/// resuelven NIP-01/SQLite; acá solo se valida la forma NIP-23.
library;

import 'evento.dart';

const kindArticulo = 30023;
const kindBorradorArticulo = 30024;

/// null si no es artículo/borrador o si está bien formado;
/// motivo de rechazo si no.
String? motivoArticuloInvalido(Evento evento) {
  if (evento.kind != kindArticulo &&
      evento.kind != kindBorradorArticulo) {
    return null;
  }
  List<List<String>> tags(String nombre) => [
        for (final t in evento.tags)
          if (t.isNotEmpty && t[0] == nombre) t
      ];

  if (evento.content.trim().isEmpty) {
    return 'invalid: artículo NIP-23 sin contenido';
  }
  // La editabilidad de NIP-23 vive en el `d`: sin él, cada versión
  // sería un artículo distinto y no habría reemplazo.
  final ds = tags('d');
  if (ds.length != 1 || ds.single.length < 2 || ds.single[1].isEmpty) {
    return 'invalid: artículo NIP-23 exige exactamente un tag d '
        'no vacío';
  }
  for (final nombre in ['title', 'summary', 'image', 'published_at']) {
    final encontrados = tags(nombre);
    if (encontrados.length > 1) {
      return 'invalid: tag $nombre duplicado en artículo NIP-23';
    }
    if (encontrados.isEmpty) continue;
    final tag = encontrados.single;
    if (tag.length < 2 || tag[1].trim().isEmpty) {
      return 'invalid: tag $nombre vacío en artículo NIP-23';
    }
    if (nombre == 'image' &&
        !(tag[1].startsWith('https://') ||
            tag[1].startsWith('http://'))) {
      return 'invalid: tag image de artículo NIP-23 no es URL http(s)';
    }
    if (nombre == 'published_at' &&
        !RegExp(r'^\d+$').hasMatch(tag[1])) {
      return 'invalid: published_at de artículo NIP-23 no es '
          'timestamp unix en segundos';
    }
  }
  for (final tag in tags('t')) {
    if (tag.length < 2 || tag[1].trim().isEmpty) {
      return 'invalid: tag t vacío en artículo NIP-23';
    }
  }
  return null;
}
