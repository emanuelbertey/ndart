/// Conversión de una fila de `events` a [Evento].
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'evento.dart';

Evento eventoDesdeFila(Row f) => Evento(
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
