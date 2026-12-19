/// SQL privacy gates: private events (NIP-04/17/37/78) and
/// private/hidden NIP-29 groups, with a temporary table of
/// hidden ids materialized by difference.
library;

import 'sql_query.dart';
import 'sqlite_prepared.dart';

/// WHERE clause joining several queries with OR, each with its
/// FTS prefilter inside the parentheses (sql_query.dart,
/// matchFts): counting or searching hidden events with `search`
/// also goes through the trigram index and the LIKE check only
/// verifies the candidates exactly, instead of scanning the
/// whole table. Returns the SQL text and its parameters.
(String, List<Object?>) orWhereOfQueries(List<SqlQuery> queries) {
  final parts = <String>[];
  final params = <Object?>[];
  for (final c in queries) {
    if (c.matchFts == null) {
      parts.add('(${c.where})');
      params.addAll(c.params);
    } else {
      parts.add('(${c.where} AND events.rowid IN '
          '(SELECT rowid FROM events_fts WHERE events_fts MATCH ?))');
      params
        ..addAll(c.params)
        ..add(c.matchFts);
    }
  }
  return (parts.join(' OR '), params);
}

/// Builds the SQL privacy-gate conditions over the events
/// table: [privateGate] for private kinds and [groupsGate]
/// for private/hidden NIP-29 groups. Each gate returns a WHERE
/// fragment plus its parameters, ready to AND into a query.
class SqliteGates {
  /// Creates the gates over the store's prepared-statement
  /// cache: materializing the hidden ids ran its CREATE,
  /// batched INSERT and batched DELETE unprepared, re-parsing
  /// the SQL on every REQ whose hidden set differed from the
  /// previous one. Measured AOT, same binary, alternating
  /// rounds (.tmp/bench_gates0256.dart, 5,000 ids
  /// materialized): a 1-out/1-in difference ~15.3 -> ~10.0 us,
  /// a 400-id INSERT batch ~358 -> ~234 us and a 400-id
  /// DELETE batch ~353 -> ~229 us. Same SQL, same rows.
  SqliteGates(this._prepared, {this.privateEvents = true});

  final PreparedStatements _prepared;

  /// [server] private switch: false opens the private
  /// gate entirely (development/benchmark mode, see
  /// RelayConfig.privateEvents).
  final bool privateEvents;

  /// Private-events condition: everything passes except kind 4
  /// (NIP-04, only the authenticated author or `p`-tag
  /// recipient), kind 1059 (NIP-17, requires being authenticated
  /// as the `p` tag's pubkey) and kinds 78/30078 (NIP-78) and
  /// 31234/1234/10013 (NIP-37), only their authenticated owner,
  /// that is, the event pubkey among the authenticated ones.
  (String, List<Object?>) privateGate(Set<String> authenticated) {
    if (!privateEvents) return ('1', const []);
    if (authenticated.isEmpty) {
      return ('kind NOT IN (4, 1059, 78, 30078, 31234, 1234, 10013)', const []);
    }
    final marks = List.filled(authenticated.length, '?').join(', ');
    return (
      "((kind != 1059 OR id IN (SELECT event_id FROM event_tags "
          "WHERE name = 'p' AND value IN ($marks))) AND "
          "(kind != 4 OR pubkey IN ($marks) OR id IN "
          "(SELECT event_id FROM event_tags "
          "WHERE name = 'p' AND value IN ($marks))) AND "
          "(kind NOT IN (78, 30078, 31234, 1234, 10013) "
          "OR pubkey IN ($marks)))",
      [...authenticated, ...authenticated, ...authenticated, ...authenticated],
    );
  }

  /// NIP-29 gate state: messages (`h`) of private groups and
  /// metadata (`d`, 39000-39005) of hidden groups are not
  /// served to non-members; hidden_groups.dart computes the
  /// ids from who is authenticated on the connection.
  ///
  /// The ids go to a temporary table materialized once per
  /// distinct set and the gate is a correlated NOT EXISTS
  /// per candidate row (event_tags PK + temp table PK):
  /// before it was an `IN (?, ?, ...)` with one parameter
  /// per group in every query, and SQLite rebuilt that
  /// ephemeral index per REQ (5,000 private+hidden groups =
  /// 10,000 parameters: REQ kinds[1] limit=1 48.1 ms and
  /// COUNT 27.4 ms median with banco/bench_grupos.py; with
  /// ~16,000 groups it also passed SQLite's variable limit
  /// and the REQ died). The table is TEMP on this single
  /// connection and all access is synchronous on the main
  /// isolate, without interleaving. The sets are treated as
  /// immutable (hiddenGroups caches and shares them). When
  /// the set changes only the difference is applied
  /// (in/out), the whole table is not reloaded: two users
  /// alternating REQs — anonymous hiding 5,000 groups and a
  /// member of 1 hiding 4,999 — paid deleting and
  /// reinserting 10,000 rows on every REQ (measured with
  /// banco/bench_grupos_alternados.py: 0.43 ms alone →
  /// 14.0 ms alternating). Full reload only the first time
  /// or when more than half changes, where the difference
  /// does not save.
  Set<String>? _tmpMessages;
  Set<String>? _tmpMetadata;

  void _materializeHidden(Set<String> messages, Set<String> metadata) {
    bool same(Set<String>? stored, Set<String> next) =>
        stored != null &&
        (identical(stored, next) ||
            (stored.length == next.length && stored.containsAll(next)));
    if (same(_tmpMessages, messages) && same(_tmpMetadata, metadata)) {
      return;
    }
    _prepared.executePrepared(
        'CREATE TEMP TABLE IF NOT EXISTS hidden_groups_tmp '
        '(id TEXT NOT NULL, type INTEGER NOT NULL, '
        'PRIMARY KEY (id, type))',
        const []);
    void load(Iterable<String> ids, int type) {
      final list = ids.toList();
      // Batches of 400: 800 parameters per statement, far from the cap.
      for (var i = 0; i < list.length; i += 400) {
        final batch =
            list.sublist(i, i + 400 > list.length ? list.length : i + 400);
        _prepared.executePrepared(
            'INSERT OR IGNORE INTO hidden_groups_tmp (id, type) VALUES '
            '${List.filled(batch.length, '(?, ?)').join(', ')}',
            [
              for (final id in batch) ...[id, type]
            ]);
      }
    }

    void delete(Iterable<String> ids, int type) {
      final list = ids.toList();
      for (var i = 0; i < list.length; i += 400) {
        final batch =
            list.sublist(i, i + 400 > list.length ? list.length : i + 400);
        _prepared.executePrepared(
            'DELETE FROM hidden_groups_tmp WHERE type = ? AND id IN '
            '(${List.filled(batch.length, '?').join(', ')})',
            [type, ...batch]);
      }
    }

    final beforeMessages = _tmpMessages;
    final beforeMetadata = _tmpMetadata;
    if (beforeMessages == null || beforeMetadata == null) {
      _prepared.executePrepared('DELETE FROM hidden_groups_tmp', const []);
      load(messages, 0);
      load(metadata, 1);
    } else {
      // Manual iteration collecting only what changes:
      // Set.difference x4 over 5,000 ids cost more than the
      // SQL difference update it enables.
      (List<String>, List<String>) difference(
          Set<String> before, Set<String> next) {
        if (identical(before, next)) return (const [], const []);
        return (
          [
            for (final id in before)
              if (!next.contains(id)) id
          ],
          [
            for (final id in next)
              if (!before.contains(id)) id
          ],
        );
      }

      final (salenMensajes, entranMensajes) =
          difference(beforeMessages, messages);
      final (salenMetadatos, entranMetadatos) =
          difference(beforeMetadata, metadata);
      final changes = salenMensajes.length +
          entranMensajes.length +
          salenMetadatos.length +
          entranMetadatos.length;
      final total = beforeMessages.length +
          beforeMetadata.length +
          messages.length +
          metadata.length;
      if (changes * 2 > total) {
        _prepared.executePrepared('DELETE FROM hidden_groups_tmp', const []);
        load(messages, 0);
        load(metadata, 1);
      } else {
        delete(salenMensajes, 0);
        load(entranMensajes, 0);
        delete(salenMetadatos, 1);
        load(entranMetadatos, 1);
      }
    }
    _tmpMessages = messages;
    _tmpMetadata = metadata;
  }

  /// NIP-29 condition: messages (`h` tag) of private groups
  /// and metadata (`d` tag, kinds 39000-39005) of hidden
  /// groups are not served to non-members. The hidden ids are
  /// computed by hidden_groups.dart from who is authenticated
  /// on the connection, and materialized in a temporary table
  /// updated by difference (see the note on the fields above).
  /// Returns `1` (always true) when nothing is hidden.
  (String, List<Object?>) groupsGate(
      Set<String> messages, Set<String> metadata) {
    if (messages.isEmpty && metadata.isEmpty) return ('1', const []);
    _materializeHidden(messages, metadata);
    String notExists(String tag, int type) =>
        'NOT EXISTS (SELECT 1 FROM event_tags t '
        'JOIN hidden_groups_tmp o ON o.id = t.value AND o.type = $type '
        "WHERE t.event_id = events.id AND t.name = '$tag')";
    final conditions = <String>[
      if (messages.isNotEmpty) notExists('h', 0),
      if (metadata.isNotEmpty)
        '(kind NOT BETWEEN 39000 AND 39005 OR ${notExists('d', 1)})',
    ];
    return (conditions.join(' AND '), const []);
  }
}
