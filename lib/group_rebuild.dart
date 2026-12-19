/// Rebuilding a NIP-29 group's state from the stored events
/// (the moderation sequence plus the metadata this relay
/// signed), backed by the store-wide LRU cache. There is no
/// separate group table: the stored events are the source of
/// truth, and [groupState] replays them whenever the cache
/// misses.
library;

import 'group_state.dart';
import 'session.dart';
import 'group_tags.dart';

/// The rebuilt state of group [id], or null when it is not a
/// group managed by this relay. Served from the store-wide
/// LRU cache when present (a hit also marks the entry as
/// recently used); on a miss the state is rebuilt with
/// [rebuildGroup] and cached, including the null result
/// for unknown groups, so repeated lookups stay cheap.
/// Callers that change a group must invalidate its entry.
GroupState? groupState(Session session, String id) {
  final states = session.globalGroupCache.states;
  if (states.containsKey(id)) {
    return states[id] as GroupState?; // touch = recent (LRU)
  }
  final state = rebuildGroup(session, id);
  states.save(id, state);
  return state;
}

/// Rebuilds the state of group [id] from scratch, bypassing
/// the cache; null when the group does not exist on this
/// relay. Two sources are merged, in this order:
///
/// 1. The metadata this relay itself signed (kinds 39000,
///    39001 and 39002 with a `d` tag equal to [id]): 39000
///    marks the group as existing and sets its fields and
///    flags, 39001 seeds members with their roles and 39002
///    seeds members without roles. This is what lets a
///    migrated or forked group exist here even without a
///    local moderation sequence.
/// 2. The stored moderation sequence (kinds 9000, 9001,
///    9002, 9005, 9007 and 9010 with an `h` tag equal to
///    [id]), replayed in insertion order: 9007 creates the
///    group and makes its signer member and admin, 9000
///    adds a member with optional roles, 9001 removes one,
///    9002 replaces the metadata and 9010 replaces the pin
///    list with its `e`/`a` tags. Kind 9005 (delete-event)
///    is part of the sequence but changes no group state.
GroupState? rebuildGroup(Session session, String id) {
  // Both selects go through the prepared-statement cache:
  // `db.select` re-parsed their SQL on every cache-miss
  // rebuild (measured AOT, .tmp/bench_group0756.dart,
  // in-memory DB with 5,200 events: the metas select
  // ~29 to ~18 us, the 200-row moderation select ~620 to
  // ~590 us, and with the direct tags decode in
  // groupEventFromRow the whole rebuild ~970 to ~820 us).
  // Same SQL, same rows.
  final prepared = session.store.prepared;
  final state = GroupState(id);
  // Migration/fork: relay-signed 39000 metadata with no local
  // moderation sequence still defines the group.
  final identity = session.identity;
  if (identity != null) {
    final metas = prepared.selectPrepared(
        'SELECT * FROM events WHERE kind IN (39000, 39001, 39002) '
        'AND pubkey = ? AND id IN (SELECT event_id FROM event_tags '
        "WHERE name = 'd' AND value = ?) ORDER BY kind",
        [identity.publicKey, id]);
    for (final f in metas) {
      final e = groupEventFromRow(f);
      if (e.kind == 39000) {
        state.exists = true;
        applyGroupMetadata(state, e);
      } else if (e.kind == 39001) {
        for (final t in groupTags(e, 'p')) {
          if (t.length >= 2) {
            state.members.add(t[1]);
            state.roles[t[1]] = t.sublist(2).toSet();
          }
        }
      } else {
        for (final t in groupTags(e, 'p')) {
          if (t.length >= 2) state.members.add(t[1]);
        }
      }
    }
  }
  final rows = prepared.selectPrepared(
      'SELECT * FROM events WHERE kind IN '
      '(9000, 9001, 9002, 9005, 9007, 9010) AND id IN '
      '(SELECT event_id FROM event_tags WHERE name = ? AND value = ?) '
      'ORDER BY rowid ASC',
      ['h', id]);
  for (final f in rows) {
    final e = groupEventFromRow(f);
    switch (e.kind) {
      case 9007:
        state.exists = true;
        state.members.add(e.pubkey);
        state.roles[e.pubkey] = {'admin'};
        if (e.tags.any(
            (t) => groupFields.contains(t[0]) || groupFlags.contains(t[0]))) {
          applyGroupMetadata(state, e);
        }
      case 9000:
        final p = groupTags(e, 'p');
        if (p.isNotEmpty && p.first.length >= 2) {
          final who = p.first[1];
          state.members.add(who);
          if (p.first.length > 2) {
            state.roles[who] = p.first.sublist(2).toSet();
          }
        }
      case 9001:
        final p = groupTags(e, 'p');
        if (p.isNotEmpty && p.first.length >= 2) {
          state.members.remove(p.first[1]);
          state.roles.remove(p.first[1]);
        }
      case 9002:
        applyGroupMetadata(state, e);
      case 9010:
        state.pins
          ..clear()
          ..addAll([
            for (final t in e.tags)
              if (t.length >= 2 && (t[0] == 'e' || t[0] == 'a')) [t[0], t[1]],
          ]);
    }
  }
  return state.exists ? state : null;
}
