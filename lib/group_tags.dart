/// Tag and SQLite-row helpers for NIP-29 groups.
///
/// Small shared utilities used by the group modules
/// (validation, moderation, membership, reconstruction and
/// the read/broadcast gate) to pull values out of an
/// [Event]'s tags and to rebuild an [Event] from a row of
/// the `events` table.
library;

import 'event.dart';
import 'event_row.dart';

/// Every tag named [name] in [e], in the order they appear
/// in the event. Empty tags are skipped; a matching tag is
/// returned as stored, even when it carries no value after
/// its name.
List<List<String>> groupTags(Event e, String name) => [
      for (final t in e.tags)
        if (t.isNotEmpty && t[0] == name) t
    ];

/// The first value of the first tag named [name] in [e],
/// or null when no such tag exists or that first tag carries
/// no value. Only the first match is considered: a later tag
/// of the same name with a value does not rescue an empty
/// first one.
String? groupTagValue(Event e, String name) {
  // First tag of that name, without building the full list:
  // an event may carry 2,000 tags and this runs on broadcast.
  for (final t in e.tags) {
    if (t.isNotEmpty && t[0] == name) {
      return t.length < 2 ? null : t[1];
    }
  }
  return null;
}

/// Rebuilds an [Event] from one row [row] of the `events`
/// table, reading the `id`, `pubkey`, `created_at`, `kind`,
/// `tags` (JSON text), `content` and `sig` columns. Tag
/// values are stringified, so a row stored by another writer
/// still yields the usual list-of-strings shape: the decode
/// goes through [decodeStoredTags], whose generic fallback
/// is exactly that stringifying decode, while the stored
/// array-of-string-arrays shape is scanned directly instead
/// of `jsonDecode` building every list and string (measured
/// AOT, .tmp/bench_group0756.dart, 200 moderation rows:
/// ~261 to ~170 us for the row-to-event pass of a group
/// rebuild). The event is not re-validated here; callers
/// that need that check [Event.validate] themselves.
Event groupEventFromRow(dynamic row) => Event(
      id: row['id'] as String,
      pubkey: row['pubkey'] as String,
      createdAt: row['created_at'] as int,
      kind: row['kind'] as int,
      tags: decodeStoredTags(row['tags'] as String),
      content: row['content'] as String,
      sig: row['sig'] as String,
    );
