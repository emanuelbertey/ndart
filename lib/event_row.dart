/// Conversión de una fila de `events` a [Event].
///
/// Converts one row of the `events` table into an [Event].
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'event.dart';

/// Builds an [Event] from a row of the `events` table.
///
/// The row must carry the `id`, `pubkey`, `created_at`, `kind`,
/// `tags`, `content` and `sig` columns. The `tags` column is
/// stored as JSON text and is decoded back into the list of
/// string lists the event carries; every tag value is turned
/// into a string, so numbers stored in the JSON come back as
/// their decimal text.
Event eventFromRow(Row f) => Event(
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
