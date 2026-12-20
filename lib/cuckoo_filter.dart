/// Cuckoo filter for known event ids and banned pubkeys:
/// 16-bit fingerprints, buckets of 4, two possible buckets
/// per key. No match means the key is definitely absent, so
/// the caller skips SQLite; a match only means "maybe"
/// (false positives exist) and the caller verifies against
/// the database. There are never false negatives while the
/// filter is not [saturated]: a banned pubkey or a stored
/// event id always matches. Unlike a bloom filter it can
/// delete (unban).
///
/// Keys are 64-hex ids/pubkeys, already SHA256 output, so
/// their own bytes are the hash: the first 8 bytes pick the
/// bucket and the next 2 are the fingerprint, with no
/// re-hashing. Measured AOT against variants (.tmp/
/// bench_cuckoo_variants.dart, 500k keys): bucket 4 direct
/// bytes add ~48 ns, hit ~39, miss ~26, false positives
/// 26/500k (0.005%); re-hashing with splitmix64 cost more
/// (51/42/28), bucket 8 was slower and dirtier (54/43/38,
/// 45 false positives), and 95% load still held every key
/// with 45 false positives. Semi-sorted packed buckets save
/// 1 bit per fingerprint but the reference C++ benchmark
/// (efficient/cuckoofilter) runs them at about half the
/// lookup rate, so they were not adopted.
library;

import 'dart:typed_data';

/// Approximate set of 64-hex keys with no false negatives
/// (until [saturated]) and a small false-positive rate.
class CuckooFilter {
  /// Creates a filter holding about [capacity] keys in
  /// [bytesBudget] bytes of table, whichever is smaller.
  /// The table is a power-of-two number of 4-slot buckets
  /// of 2-byte fingerprints.
  CuckooFilter({required int bytesBudget})
      : _buckets = _bucketsFor(bytesBudget),
        _table = Uint16List(_bucketsFor(bytesBudget) * 4);

  final int _buckets;
  final Uint16List _table;
  int _count = 0;
  int _rng = 0x9E3779B97F4A7C15;

  // One displaced fingerprint that could not be placed,
  // kept aside like the paper's victim cache so its key
  // still matches. A second failure saturates the filter.
  int _victimFp = 0;
  int _victimBucket = -1;
  bool _saturated = false;

  /// Keys currently held (approximate once saturated).
  int get count => _count;

  /// Table size in bytes.
  int get bytes => _table.lengthInBytes;

  /// True once an insert could not be placed even in the
  /// victim slot: [mightContain] then always answers true
  /// and callers fall back to the database for everything,
  /// which is correct, just without the shortcut.
  bool get saturated => _saturated;

  static int _bucketsFor(int bytesBudget) {
    var buckets = 16;
    while (buckets * 2 * 4 * 2 <= bytesBudget) {
      buckets <<= 1;
    }
    return buckets;
  }

  // First 8 bytes of the hex key as an int (bucket source)
  // and bytes 8-9 as the fingerprint. Keys shorter than
  // that (never for ids/pubkeys) hash by their characters.
  static (int, int) _parts(String hex) {
    if (hex.length < 20) {
      var h = 0x811c9dc5;
      for (final c in hex.codeUnits) {
        h = (h ^ c) * 0x01000193;
      }
      var fp = (h >>> 16) & 0xFFFF;
      if (fp == 0) fp = 0xACE1;
      return (h, fp);
    }
    int nibble(int i) {
      final c = hex.codeUnitAt(i);
      return c <= 0x39 ? c - 0x30 : (c | 0x20) - 0x57;
    }

    var h = 0;
    for (var i = 0; i < 16; i++) {
      h = (h << 4) | nibble(i);
    }
    var fp = 0;
    for (var i = 16; i < 20; i++) {
      fp = (fp << 4) | nibble(i);
    }
    if (fp == 0) fp = 0xACE1;
    return (h, fp);
  }

  int _alt(int bucket, int fp) =>
      (bucket ^ ((fp * 0x9E3779B1) >>> 16)) & (_buckets - 1);

  bool _inBucket(int bucket, int fp) {
    final base = bucket * 4;
    return _table[base] == fp ||
        _table[base + 1] == fp ||
        _table[base + 2] == fp ||
        _table[base + 3] == fp;
  }

  /// False means [hex] is definitely not in the set.
  /// True means it may be: verify against the database.
  bool mightContain(String hex) {
    if (_saturated) return true;
    final (h, fp) = _parts(hex);
    final b1 = h & (_buckets - 1);
    if (_inBucket(b1, fp) || _inBucket(_alt(b1, fp), fp)) return true;
    return _victimFp == fp &&
        (_victimBucket == b1 || _victimBucket == _alt(b1, fp));
  }

  /// Adds [hex]. Returns false when the filter saturated;
  /// the key may then not match later, which is why
  /// [mightContain] answers true for everything from then
  /// on (degrade to the database, never a false negative).
  bool add(String hex) {
    if (_saturated) return false;
    // No mightContain shortcut: two distinct keys can share
    // a fingerprint and bucket, and each needs its own slot
    // so removing one never hides the other.
    final (h, startFp) = _parts(hex);
    var fp = startFp;
    var bucket = h & (_buckets - 1);
    for (var kick = 0; kick < 500; kick++) {
      final base = bucket * 4;
      for (var i = 0; i < 4; i++) {
        if (_table[base + i] == 0) {
          _table[base + i] = fp;
          _count++;
          return true;
        }
      }
      _rng = _rng * 0x2545F4914F6CDD1D + 1;
      final slot = base + ((_rng >>> 16) & 3);
      final displaced = _table[slot];
      _table[slot] = fp;
      fp = displaced;
      bucket = _alt(bucket, fp);
    }
    if (_victimFp == 0) {
      _victimFp = fp;
      _victimBucket = bucket;
      _count++;
      return true;
    }
    _saturated = true;
    return false;
  }

  /// Removes one occurrence of [hex] (unban). Removing a
  /// key that was never added can evict a colliding
  /// fingerprint, so callers remove only keys they added;
  /// the database check on a match keeps that safe anyway
  /// for bans, and duplicate checks re-verify in SQLite.
  bool remove(String hex) {
    final (h, fp) = _parts(hex);
    final b1 = h & (_buckets - 1);
    for (final bucket in [b1, _alt(b1, fp)]) {
      final base = bucket * 4;
      for (var i = 0; i < 4; i++) {
        if (_table[base + i] == fp) {
          _table[base + i] = 0;
          _count--;
          return true;
        }
      }
    }
    if (_victimFp == fp &&
        (_victimBucket == b1 || _victimBucket == _alt(b1, fp))) {
      _victimFp = 0;
      _victimBucket = -1;
      _count--;
      return true;
    }
    return false;
  }
}
