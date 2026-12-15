/// NIP-23 artículos largos, parte relay: kind 30023 direccionable
/// en Markdown con tag `d` (identidad editable), metadata opcional
/// `title`/`summary`/`image`/`published_at` y temas `t`. Kind
/// 30024 es el borrador deprecado (mismo formato, contenido
/// cifrado por el cliente; NIP-37 es el camino preferido hoy).
/// El reemplazo por autor+kind+`d` y los filtros `#d`/`#t` ya los
/// resuelven NIP-01/SQLite; acá solo se valida la forma NIP-23.
///
/// NIP-23 long-form articles, relay side: kind 30023 is an
/// addressable Markdown article whose `d` tag is its editable
/// identity, with optional `title`/`summary`/`image`/
/// `published_at` metadata and `t` topic tags. Kind 30024 is
/// the deprecated draft (same shape, content encrypted by the
/// client; NIP-37 is the preferred path today). Replacement by
/// author+kind+`d` and the `#d`/`#t` filters are already
/// handled by NIP-01/SQLite; this file only validates the
/// NIP-23 shape.
library;

import 'evento.dart';

/// NIP-23 long-form article kind (addressable, Markdown).
const kindArticulo = 30023;

/// NIP-23 deprecated draft kind (same shape as [kindArticulo],
/// content encrypted by the client).
const kindBorradorArticulo = 30024;

/// null si no es artículo/borrador o si está bien formado;
/// motivo de rechazo si no.
///
/// Returns null when [evento] is not an article/draft or is
/// well formed; otherwise the rejection reason. A well-formed
/// article has non-empty content, exactly one non-empty `d`
/// tag, at most one non-empty `title`, `summary`, `image`
/// (an http(s) URL) and `published_at` (unix seconds) tag,
/// and no empty `t` topic tags.
String? motivoArticuloInvalido(Evento evento) {
  if (evento.kind != kindArticulo && evento.kind != kindBorradorArticulo) {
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
  // NIP-23 editability lives in the `d` tag: without it, every
  // version would be a different article and nothing would be
  // replaced.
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
        !(tag[1].startsWith('https://') || tag[1].startsWith('http://'))) {
      return 'invalid: tag image de artículo NIP-23 no es URL http(s)';
    }
    if (nombre == 'published_at' && !RegExp(r'^\d+$').hasMatch(tag[1])) {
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
