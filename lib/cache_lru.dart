/// LRU cache bounded by estimated BYTES against a per-cache MB
/// budget (see relay_config.dart): on insert, the oldest entries
/// are evicted until the cache fits its budget. Each cache has
/// its own budget, so filling one never evicts from another.
/// The caller estimates each entry's size (key + value + object
/// overhead); it is a reasonable, predictable ceiling, not an
/// exact heap measurement. A single entry larger than the whole
/// budget is not stored.
library;

/// One cached entry: its value, estimated cost and the
/// second-chance bit a read sets (see [CacheLruBytes]).
class _Entry<V> {
  _Entry(this.value, this.cost);

  final V value;
  final int cost;

  /// Set by every read, cleared by the eviction scan when
  /// it gives this entry its second chance.
  bool referenced = false;
}

/// A least-recently-used cache bounded by estimated bytes,
/// approximated with second chance (CLOCK): reading a key
/// only sets its entry's referenced bit, and the eviction
/// scan on insert rotates referenced entries to the young
/// end, clearing the bit, evicting the first unreferenced
/// one. Exact LRU promoted on every read (remove + insert
/// in the insertion-ordered map), and that promotion was
/// most of what was left of a hot-cache hit once the
/// generation read is paid: before/after binaries
/// alternated in process (13,000 events, external bench,
/// AOT, sink identical) a repeated latest_1 hit went
/// ~10.9 -> ~7.5 us, latest_100 ~11.6 -> ~8.3,
/// latest_500 ~14.4 -> ~11.8 and a varied cold latest_1
/// ~13.9 -> ~9.1 (the prepared-SELECT cache promoted on
/// every cold query too), while a plain map lookup of
/// the same key is ~0.1.
/// Every cache here reads far more often than it evicts
/// (hot replies, counts, prepared SELECTs, tag INSERTs),
/// so the work moves to the rare side: at most
/// [_maxRotations] referenced entries rotate per insert,
/// which also bounds the scan when reads keep re-setting
/// every bit between inserts. Eviction order is therefore
/// approximate — a proven-hot entry can outlive a newer
/// unproven one — but the byte budget, the values served
/// and the evicted list returned by [save] are unchanged.
class CacheLruBytes<K, V> {
  /// Creates a cache with a byte [byteBudget] budget and an
  /// [estimateBytes] size estimator for each entry.
  CacheLruBytes({required this.byteBudget, required this.estimateBytes});

  /// Ceiling of estimated bytes for this cache.
  final int byteBudget;

  /// Estimated bytes of one entry (key + value + overhead).
  final int Function(K key, V value) estimateBytes;

  /// Referenced entries one insert may rotate to the young
  /// end before evicting the oldest regardless: bounds the
  /// eviction scan under read churn that re-sets every bit.
  static const _maxRotations = 16;

  // Insertion order is age order; the eviction scan
  // rotates second-chance entries to the young end.
  final _entries = <K, _Entry<V>>{};
  var _bytes = 0;

  /// Number of entries currently cached.
  int get length => _entries.length;

  /// Total estimated bytes currently cached.
  int get bytes => _bytes;

  /// Whether [key] is currently cached (does not refresh it).
  bool containsKey(K key) => _entries.containsKey(key);

  /// Cached keys, oldest first.
  Iterable<K> get keys => _entries.keys;

  /// Cached values, oldest first.
  Iterable<V> get values => _entries.values.map((e) => e.value);

  /// Cached value for [key], or null; reading it marks the
  /// entry referenced, so the next eviction scan gives it
  /// a second chance instead of evicting it first.
  V? operator [](K key) {
    final entry = _entries[key];
    if (entry == null) return null;
    entry.referenced = true;
    return entry.value;
  }

  /// Inserts [value] under [key], evicting the oldest
  /// unreferenced entries until the cache fits its budget.
  /// Returns the evicted entries so the caller can release
  /// their resources (for example, prepared statements). An
  /// entry larger than the whole budget is not stored.
  List<(K, V)> save(K key, V value) {
    final evicted = <(K, V)>[];
    final previous = _entries.remove(key);
    if (previous != null) _bytes -= previous.cost;
    final cost = estimateBytes(key, value);
    if (cost > byteBudget) {
      if (previous != null) evicted.add((key, previous.value));
      return evicted;
    }
    final entry = _Entry<V>(value, cost)
      // Replacing an entry proves the key repeats (a stale
      // hot reply re-stored, a count recomputed), so it
      // starts referenced; a first-sight entry must earn
      // its second chance with a read.
      ..referenced = previous != null;
    _entries[key] = entry;
    _bytes += cost;
    var rotations = 0;
    while (_bytes > byteBudget && _entries.length > 1) {
      final oldest = _entries.keys.first;
      final candidate = _entries[oldest]!;
      if (identical(candidate, entry)) {
        // The entry this very save inserted, rotated to
        // the front by second chances given to older
        // entries: never evict it here. Callers use what
        // they just saved (selectPrepared runs the
        // statement it stored, closing only the evicted
        // ones), and exact LRU could not evict it either:
        // alone it fits the budget, checked above. Each
        // such rotation is followed by capped rotations
        // or an eviction, so the scan still terminates.
        _entries.remove(oldest);
        _entries[oldest] = candidate;
        continue;
      }
      if (candidate.referenced && rotations < _maxRotations) {
        candidate.referenced = false;
        _entries.remove(oldest);
        _entries[oldest] = candidate;
        rotations++;
        continue;
      }
      _entries.remove(oldest);
      _bytes -= candidate.cost;
      evicted.add((oldest, candidate.value));
    }
    return evicted;
  }

  /// Removes [key] and returns its value, or null if absent.
  V? remove(K key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    _bytes -= entry.cost;
    return entry.value;
  }

  /// Drops every entry and resets the byte count to zero.
  void clear() {
    _entries.clear();
    _bytes = 0;
  }
}
