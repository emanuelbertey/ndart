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
      parts.add(
        '(${c.where} AND events.rowid IN '
        '(SELECT rowid FROM events_fts WHERE events_fts MATCH ?))',
      );
      params
        ..addAll(c.params)
        ..add(c.matchFts);
    }
  }
  return (parts.join(' OR '), params);
}

/// A short token naming a hidden-groups set exactly, for
/// cache keys (the hot REQ cache and the count cache):
/// equal sets share a token, distinct sets never do.
/// Building the key used to sort the whole set and copy
/// every id into it on every lookup — an anonymous REQ
/// hides every private group, so a latest_1 hot-cache hit
/// costing ~11.3 us without groups cost ~42.7 us with 100
/// hidden groups and ~3,170 us with 5,000, almost all of
/// it re-encoding the gate (13,000 events, external bench,
/// AOT; with the token all three land at ~11.6 us). The
/// hidden sets are shared and
/// must not be mutated (hidden_groups.dart; the temp-table
/// materialization below already relies on that), so the
/// token is memoized on the set object itself through an
/// [Expando] (weak: a dead set takes its token with it)
/// and canonicalized by content through a bounded
/// fragment map, so an equal set built elsewhere still
/// hits the same cache entry. The fragment is the sorted
/// ids with length prefixes, uniquely parseable like the
/// hot key itself. When the fragment map passes its byte
/// bound it is cleared: tokens already handed out stay
/// unique (the counter never resets), an equal set seen
/// afterwards simply gets a fresh token and misses the
/// caches once. Never use this for the authenticated set:
/// that one is mutated in place on AUTH
/// (auth_handler.dart), so it is encoded per lookup.
int gateSetToken(Set<String> ids) {
  final known = _gateSetTokens[ids];
  if (known != null) return known;
  final sorted = ids.toList()..sort();
  final b = StringBuffer()
    ..write(sorted.length)
    ..write(':');
  for (final id in sorted) {
    b
      ..write(id.length)
      ..write(':')
      ..write(id);
  }
  final fragment = b.toString();
  var token = _gateSetFragments[fragment];
  if (token == null) {
    token = ++_gateSetCounter;
    if (_gateSetFragmentBytes + fragment.length > 1 << 20) {
      _gateSetFragments.clear();
      _gateSetFragmentBytes = 0;
    }
    _gateSetFragments[fragment] = token;
    _gateSetFragmentBytes += fragment.length;
  }
  _gateSetTokens[ids] = token;
  return token;
}

final _gateSetTokens = Expando<int>('gateSetToken');
final _gateSetFragments = <String, int>{};
var _gateSetFragmentBytes = 0;
var _gateSetCounter = 0;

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
  /// rounds (external bench, 5,000 ids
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
  ///
  /// [kinds] is the filter's kind list when it has one: a
  /// clause for a kind the filter already excludes can never
  /// reject a row the filter admits, so it is left out. A
  /// kinds[1] feed used to pay the whole gate per candidate
  /// row — two `event_tags` subqueries and four copies of the
  /// authenticated list as parameters — for a condition that
  /// was true by construction (external bench, 13,000 events,
  /// cold varied, before/after binaries alternated, sink
  /// identical: tag kinds[1] limit 100 with one authenticated
  /// pubkey ~584-600 -> ~396-415 us/query, latest_100 kinds[1]
  /// authenticated ~238-285 -> ~210-213, absent-author miss
  /// kinds[1] ~44.4-45.5 -> ~35.3-36.0 authenticated and
  /// ~34.0-35.0 -> ~29.5-30.3 anonymous; no-kinds shapes
  /// unchanged, and the gate string itself is only ~0.65 us,
  /// the rest was SQLite evaluating it per row). With
  /// no private kind admitted the gate is `1`; anonymous with
  /// only private kinds admitted it is `0`, and the anonymous
  /// NOT IN narrows to the private kinds actually admitted.
  /// Same rows either way: every dropped clause is implied by
  /// the filter's own `kind IN (...)`.
  (String, List<Object?>) privateGate(
    Set<String> authenticated, {
    Iterable<int>? kinds,
  }) {
    if (!privateEvents) return ('1', const []);
    if (kinds == null) {
      // No kind list to narrow by: the full gate, built as
      // one interpolation (the clause list below measured
      // ~0.65 us slower per call on this path).
      if (authenticated.isEmpty) {
        return (
          'kind NOT IN (4, 1059, 78, 30078, 31234, 1234, 10013)',
          const [],
        );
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
        [
          ...authenticated,
          ...authenticated,
          ...authenticated,
          ...authenticated,
        ],
      );
    }
    final admitted = kinds.toSet();
    bool may(int kind) => admitted.contains(kind);
    final owner = admitted.any(const {78, 30078, 31234, 1234, 10013}.contains);
    if (!may(4) && !may(1059) && !owner) return ('1', const []);
    if (authenticated.isEmpty) {
      final hidden = [
        for (final kind in const [4, 1059, 78, 30078, 31234, 1234, 10013])
          if (admitted.contains(kind)) kind,
      ];
      if (hidden.length == admitted.length) return ('0', const []);
      return ('kind NOT IN (${hidden.join(', ')})', const []);
    }
    final marks = List.filled(authenticated.length, '?').join(', ');
    final clauses = <String>[];
    final params = <Object?>[];
    if (may(1059)) {
      clauses.add(
        "(kind != 1059 OR id IN (SELECT event_id FROM event_tags "
        "WHERE name = 'p' AND value IN ($marks)))",
      );
      params.addAll(authenticated);
    }
    if (may(4)) {
      clauses.add(
        "(kind != 4 OR pubkey IN ($marks) OR id IN "
        "(SELECT event_id FROM event_tags "
        "WHERE name = 'p' AND value IN ($marks)))",
      );
      params
        ..addAll(authenticated)
        ..addAll(authenticated);
    }
    if (owner) {
      clauses.add(
        "(kind NOT IN (78, 30078, 31234, 1234, 10013) "
        "OR pubkey IN ($marks))",
      );
      params.addAll(authenticated);
    }
    return ('(${clauses.join(' AND ')})', params);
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
  /// COUNT 27.4 ms median with an external bench; with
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
  /// an external bench: 0.43 ms alone →
  /// 14.0 ms alternating). Full reload only the first time
  /// or when more than half changes, where the difference
  /// does not save.
  Set<String>? _tmpMessages;
  Set<String>? _tmpMetadata;

  void _materializeHidden(Set<String> messages, Set<String> metadata) {
    // Equal tokens prove equal sets without walking both
    // (containsAll over 100 ids was ~2.8 us of every hit
    // whose set object differed from the materialized
    // one); unequal tokens prove nothing after a fragment
    // map clear, so the walk stays as the fallback.
    bool same(Set<String>? stored, Set<String> next) =>
        stored != null &&
        (identical(stored, next) ||
            (stored.length >= 2 &&
                stored.length == next.length &&
                gateSetToken(stored) == gateSetToken(next)) ||
            (stored.length == next.length && stored.containsAll(next)));
    if (same(_tmpMessages, messages) && same(_tmpMetadata, metadata)) {
      return;
    }
    _prepared.executePrepared(
      'CREATE TEMP TABLE IF NOT EXISTS hidden_groups_tmp '
      '(id TEXT NOT NULL, type INTEGER NOT NULL, '
      'PRIMARY KEY (id, type))',
      const [],
    );
    void load(Iterable<String> ids, int type) {
      final list = ids.toList();
      // Batches of 400: 800 parameters per statement, far from the cap.
      for (var i = 0; i < list.length; i += 400) {
        final batch = list.sublist(
          i,
          i + 400 > list.length ? list.length : i + 400,
        );
        _prepared.executePrepared(
          'INSERT OR IGNORE INTO hidden_groups_tmp (id, type) VALUES '
          '${List.filled(batch.length, '(?, ?)').join(', ')}',
          [
            for (final id in batch) ...[id, type],
          ],
        );
      }
    }

    void delete(Iterable<String> ids, int type) {
      final list = ids.toList();
      for (var i = 0; i < list.length; i += 400) {
        final batch = list.sublist(
          i,
          i + 400 > list.length ? list.length : i + 400,
        );
        _prepared.executePrepared(
          'DELETE FROM hidden_groups_tmp WHERE type = ? AND id IN '
          '(${List.filled(batch.length, '?').join(', ')})',
          [type, ...batch],
        );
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
        Set<String> before,
        Set<String> next,
      ) {
        if (identical(before, next)) return (const [], const []);
        return (
          [
            for (final id in before)
              if (!next.contains(id)) id,
          ],
          [
            for (final id in next)
              if (!before.contains(id)) id,
          ],
        );
      }

      final (removedMessages, addedMessages) = difference(
        beforeMessages,
        messages,
      );
      final (removedMetadata, addedMetadata) = difference(
        beforeMetadata,
        metadata,
      );
      final changes =
          removedMessages.length +
          addedMessages.length +
          removedMetadata.length +
          addedMetadata.length;
      final total =
          beforeMessages.length +
          beforeMetadata.length +
          messages.length +
          metadata.length;
      if (changes * 2 > total) {
        _prepared.executePrepared('DELETE FROM hidden_groups_tmp', const []);
        load(messages, 0);
        load(metadata, 1);
      } else {
        delete(removedMessages, 0);
        load(addedMessages, 0);
        delete(removedMetadata, 1);
        load(addedMetadata, 1);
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
  ///
  /// The fragment itself names no group: the ids travel
  /// through the temporary table, so which of the three
  /// constant fragments applies depends only on which sets
  /// are non-empty, never on their content. It used to be
  /// interpolated and joined fresh on every call — and this
  /// runs on every REQ (the hot-cache lookup materializes
  /// the table and discards the fragment, then the cold path
  /// builds it again per filter) and every COUNT, even when
  /// the hidden set had not changed. Distinct sets sharing
  /// a fragment is safe precisely because the gate reads
  /// the materialized table, which [_materializeHidden]
  /// still updates by difference before any query runs.
  (String, List<Object?>) groupsGate(
    Set<String> messages,
    Set<String> metadata,
  ) {
    if (messages.isEmpty && metadata.isEmpty) return ('1', const []);
    _materializeHidden(messages, metadata);
    if (metadata.isEmpty) return _messagesGate;
    if (messages.isEmpty) return _metadataGate;
    return _bothGate;
  }

  static const _messagesGate = (
    'NOT EXISTS (SELECT 1 FROM event_tags t '
        'JOIN hidden_groups_tmp o ON o.id = t.value AND o.type = 0 '
        "WHERE t.event_id = events.id AND t.name = 'h')",
    <Object?>[],
  );
  static const _metadataGate = (
    '(kind NOT BETWEEN 39000 AND 39005 OR '
        'NOT EXISTS (SELECT 1 FROM event_tags t '
        'JOIN hidden_groups_tmp o ON o.id = t.value AND o.type = 1 '
        "WHERE t.event_id = events.id AND t.name = 'd'))",
    <Object?>[],
  );
  static const _bothGate = (
    'NOT EXISTS (SELECT 1 FROM event_tags t '
        'JOIN hidden_groups_tmp o ON o.id = t.value AND o.type = 0 '
        "WHERE t.event_id = events.id AND t.name = 'h') AND "
        '(kind NOT BETWEEN 39000 AND 39005 OR '
        'NOT EXISTS (SELECT 1 FROM event_tags t '
        'JOIN hidden_groups_tmp o ON o.id = t.value AND o.type = 1 '
        "WHERE t.event_id = events.id AND t.name = 'd'))",
    <Object?>[],
  );
}
