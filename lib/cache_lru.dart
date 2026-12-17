/// LRU cache bounded by estimated BYTES against a per-cache MB
/// budget (see relay_config.dart): on insert, the oldest entries
/// are evicted until the cache fits its budget. Each cache has
/// its own budget, so filling one never evicts from another.
/// The caller estimates each entry's size (key + value + object
/// overhead); it is a reasonable, predictable ceiling, not an
/// exact heap measurement. A single entry larger than the whole
/// budget is not stored.
library;

/// A least-recently-used cache bounded by estimated bytes.
///
/// Reading a key marks it as most recent; inserting evicts the
/// oldest entries until the estimated total fits the budget.
class CacheLruBytes<K, V> {
  /// Creates a cache with a byte [byteBudget] budget and an
  /// [estimateBytes] size estimator for each entry.
  CacheLruBytes({required this.byteBudget, required this.estimateBytes});

  /// Ceiling of estimated bytes for this cache.
  final int byteBudget;

  /// Estimated bytes of one entry (key + value + overhead).
  final int Function(K key, V value) estimateBytes;

  // Insertion order is age order (reinserted when touched).
  final _entries = <K, (V, int)>{};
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
  Iterable<V> get values => _entries.values.map((e) => e.$1);

  /// Cached value for [key], or null; reading it marks it as
  /// most recently used.
  V? operator [](K key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    _entries[key] = entry;
    return entry.$1;
  }

  /// Inserts [value] under [key], evicting the oldest entries
  /// until the cache fits its budget. Returns the evicted
  /// entries so the caller can release their resources (for
  /// example, prepared statements). An entry larger than the
  /// whole budget is not stored.
  List<(K, V)> save(K key, V value) {
    final evicted = <(K, V)>[];
    final previous = _entries.remove(key);
    if (previous != null) _bytes -= previous.$2;
    final cost = estimateBytes(key, value);
    if (cost > byteBudget) {
      if (previous != null) evicted.add((key, previous.$1));
      return evicted;
    }
    _entries[key] = (value, cost);
    _bytes += cost;
    while (_bytes > byteBudget && _entries.length > 1) {
      final oldest = _entries.keys.first;
      final entry = _entries.remove(oldest)!;
      _bytes -= entry.$2;
      evicted.add((oldest, entry.$1));
    }
    return evicted;
  }

  /// Removes [key] and returns its value, or null if absent.
  V? remove(K key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    _bytes -= entry.$2;
    return entry.$1;
  }

  /// Drops every entry and resets the byte count to zero.
  void clear() {
    _entries.clear();
    _bytes = 0;
  }
}
