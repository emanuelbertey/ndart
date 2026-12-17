/// Bounded NIP-29 group caches, GLOBAL per store: group state
/// by id and hidden-group sets by authenticated set, shared by
/// every relay session. There is one cache per store with its
/// own MB budget (the groups budget in relay.toml; three
/// quarters for states, one quarter for hidden sets) and LRU
/// eviction by estimated bytes: the oldest entry goes first.
/// Two relays or stores in the same process share nothing
/// (the cache is keyed weakly by store).
///
/// Without a cap these grew forever with client-chosen keys:
/// the state cache fills with the `h` tag of any broadcast
/// EVENT (fake ids, values up to ~128 KiB) and the hidden one
/// with every new authenticated set, copying the whole private
/// group set per entry. Measured with
/// banco/bench_cache_grupos.dart: 20,000 fake 256-character ids
/// = 20,000 entries and RSS +39.4 MB; 1,000 authenticated sets
/// with 1,000 private groups = RSS +53.2 MB. Evicting is safe:
/// state is rebuilt from the stored events and the hidden
/// result is recomputed.
library;

import 'sqlite_store.dart';
import 'cache_lru.dart';
import 'relay_config.dart';
import 'group_state.dart';
import 'session.dart';

/// The global group cache of one store. The [hidden] sets are
/// shared between requests: do not mutate them.
class GroupCache {
  /// Creates the cache with the byte budgets from [config]:
  /// three quarters for group states, one quarter for hidden
  /// sets.
  GroupCache(this.config)
      : states = CacheLruBytes<String, Object?>(
          byteBudget: config.groupBytes * 3 ~/ 4,
          estimateBytes: _estimateState,
        ),
        hidden = CacheLruBytes<String,
            ({Set<String> messages, Set<String> metadata})>(
          byteBudget: config.groupBytes ~/ 4,
          estimateBytes: (key, v) =>
              key.length +
              64 +
              v.messages.fold<int>(0, (s, id) => s + id.length + 48) +
              v.metadata.fold<int>(0, (s, id) => s + id.length + 48),
        );

  /// The relay configuration the byte budgets came from.
  final RelayConfig config;

  /// Rebuilt state by group id (a GroupState, or null when
  /// the id is not a managed group; null is cached too).
  final CacheLruBytes<String, Object?> states;

  /// Hidden groups by authenticated set. This runs on every
  /// REQ, COUNT and NEG-OPEN, and without a cache each request
  /// paid two SELECT DISTINCT scans plus a walk over every
  /// group (5,000 private/hidden groups: REQ kinds[1] limit=1
  /// 48.1 ms median, banco/bench_grupos.py).
  final CacheLruBytes<String, ({Set<String> messages, Set<String> metadata})>
      hidden;

  /// Estimated bytes of a state: id + members/roles/fields/
  /// pins with per-entry overhead. A giant fake id (an `h` tag
  /// of up to ~128 KiB) costs what it occupies and evicts
  /// accordingly.
  static int _estimateState(String id, Object? state) {
    var bytes = id.length + 64;
    if (state is GroupState) {
      bytes += state.members.fold<int>(0, (s, m) => s + m.length + 48);
      bytes += state.roles.values.fold<int>(
          0,
          (s, roles) =>
              s + roles.fold<int>(0, (r, role) => r + role.length + 32));
      bytes += state.fields.entries
          .fold<int>(0, (s, e) => s + e.key.length + e.value.length + 48);
      bytes += state.pins.fold<int>(
          0, (s, pin) => s + pin.fold<int>(0, (r, v) => r + v.length + 32));
    }
    return bytes;
  }

  /// Invalidates one group (or all of them when [id] is null)
  /// and always clears the hidden sets: a group, membership or
  /// flag change affects every session, so global invalidation
  /// is the correct one. Evicted state is rebuilt from the
  /// stored events on next use.
  void invalidate([String? id]) {
    if (id == null) {
      states.clear();
    } else {
      states.remove(id);
    }
    hidden.clear();
  }
}

/// One cache per store, held by a weak key: when the store
/// dies, its cache dies with it. The budget of whoever creates
/// it first wins (every session of a relay shares the same
/// budget in practice).
final _byStore = Expando<GroupCache>('groupCache');

/// Returns the global group cache of [store], creating it
/// with [config] on first use.
GroupCache groupCacheFor(SqliteStore store, RelayConfig config) =>
    _byStore[store] ??= GroupCache(config);

/// Invalidates the global group cache of [session]'s relay:
/// every group, membership or flag change goes through here
/// (moderation, join/leave, metadata kinds 39000-39005,
/// NIP-09 deletion, vanish, NIP-86 banevent). With no [id],
/// all cached states are dropped; the hidden sets always are.
void invalidateGroupCache(Session session, [String? id]) =>
    session.globalGroupCache.invalidate(id);
