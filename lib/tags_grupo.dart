/// Helpers de tags y de fila SQLite para los grupos NIP-29.
library;

import 'dart:convert';

import 'evento.dart';

/// Todos los tags [nombre] de [e].
List<List<String>> tagsDeGrupo(Evento e, String nombre) => [
      for (final t in e.tags)
        if (t.isNotEmpty && t[0] == nombre) t
    ];

/// Primer valor del tag [nombre], o null si no está o viene
/// sin valor.
String? tag1DeGrupo(Evento e, String nombre) {
  // Primer tag de ese nombre, sin armar la lista de todos: un
  // evento puede traer 2.000 tags y esto corre en difusión.
  for (final t in e.tags) {
    if (t.isNotEmpty && t[0] == nombre) {
      return t.length < 2 ? null : t[1];
    }
  }
  return null;
}

/// Evento desde una fila de la tabla `events`.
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
