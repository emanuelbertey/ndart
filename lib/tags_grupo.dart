/// Helpers de tags y de fila SQLite para los grupos NIP-29.
///
/// Tag and SQLite-row helpers for NIP-29 groups.
///
/// Small shared utilities used by the group modules
/// (validation, moderation, membership, reconstruction and
/// the read/broadcast gate) to pull values out of an
/// [Evento]'s tags and to rebuild an [Evento] from a row of
/// the `events` table.
library;

import 'dart:convert';

import 'evento.dart';

/// Todos los tags [nombre] de [e].
///
/// Every tag named [nombre] in [e], in the order they appear
/// in the event. Empty tags are skipped; a matching tag is
/// returned as stored, even when it carries no value after
/// its name.
List<List<String>> tagsDeGrupo(Evento e, String nombre) => [
      for (final t in e.tags)
        if (t.isNotEmpty && t[0] == nombre) t
    ];

/// Primer valor del tag [nombre], o null si no está o viene
/// sin valor.
///
/// The first value of the first tag named [nombre] in [e],
/// or null when no such tag exists or that first tag carries
/// no value. Only the first match is considered: a later tag
/// of the same name with a value does not rescue an empty
/// first one.
String? tag1DeGrupo(Evento e, String nombre) {
  // Primer tag de ese nombre, sin armar la lista de todos: un
  // evento puede traer 2.000 tags y esto corre en difusión.
  // First tag of that name, without building the full list:
  // an event may carry 2,000 tags and this runs on broadcast.
  for (final t in e.tags) {
    if (t.isNotEmpty && t[0] == nombre) {
      return t.length < 2 ? null : t[1];
    }
  }
  return null;
}

/// Evento desde una fila de la tabla `events`.
///
/// Rebuilds an [Evento] from one row [f] of the `events`
/// table, reading the `id`, `pubkey`, `created_at`, `kind`,
/// `tags` (JSON text), `content` and `sig` columns. Tag
/// values are stringified, so a row stored by another writer
/// still yields the usual list-of-strings shape. The event
/// is not re-validated here; callers that need that check
/// [Evento.validar] themselves.
Evento eventoGrupoDesdeFila(dynamic f) => Evento(
      id: f['id'] as String,
      pubkey: f['pubkey'] as String,
      createdAt: f['created_at'] as int,
      kind: f['kind'] as int,
      tags: [
        for (final t in jsonDecode(f['tags'] as String) as List)
          [for (final v in t as List) v.toString()],
      ],
      content: f['content'] as String,
      sig: f['sig'] as String,
    );
