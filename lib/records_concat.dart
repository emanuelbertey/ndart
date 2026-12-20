/// Turning the group_concat records fetch (sqlite_counts
/// .dart, records) into the exact oldest-first
/// (created_at, id) list: ids joined with no separator
/// (64 hex chars each) and dates comma-joined, both in
/// walk order.
library;

import 'dart:typed_data';

/// Compare the 64-char ids at positions [a] and [b] of the
/// concatenated [ids] without allocating substrings: hex
/// ids differ in the first few chars almost always, so
/// the loop exits early (allocating both substrings per
/// comparison measured far slower on tie-heavy sets).
int _idCompare(String ids, int a, int b) {
  final aOffset = a * 64;
  final bOffset = b * 64;
  for (var k = 0; k < 64; k++) {
    final diff = ids.codeUnitAt(aOffset + k) - ids.codeUnitAt(bOffset + k);
    if (diff != 0) return diff;
  }
  return 0;
}

/// The records in [ids]/[datesCsv] (walk order, [count]
/// entries each) sorted oldest first, ties by id, or null
/// when the dates are not plain non-negative integers
/// matching [count] (a negative created_at saved without
/// validation, say), so the caller can fall back to the
/// ordered query and stay exact.
///
/// Splitting the dates and int.parse-ing each piece, then
/// sorting (date, id) tuples, was most of the Dart side
/// of an under-cap sync: the split alone allocates one
/// string per date. The dates are scanned once into an
/// [Int64List] instead, noting whether the walk already
/// delivered them monotonic -- the kind and author index
/// walks come back newest first, so the common set is
/// exactly descending and materializes reversed with no
/// sort at all. A non-monotonic large set is radix-sorted
/// by date (four 8-bit passes over indices, no tuple or
/// comparator traffic), with equal-date groups then
/// ordered by id; small or huge-date sets keep the tuple
/// sort over the scanned dates.
List<(int, String)>? recordsFromConcat(String ids, String datesCsv, int count) {
  final dates = Int64List(count);
  var value = 0;
  var index = 0;
  var digits = 0;
  var ascending = true;
  var descending = true;
  var fits32 = true;
  final units = datesCsv.codeUnits;
  for (var i = 0; i <= units.length; i++) {
    final unit = i == units.length ? 44 : units[i];
    if (unit == 44) {
      if (digits == 0 || index >= count) return null;
      dates[index] = value;
      if (value > 0xffffffff) fits32 = false;
      if (index > 0 && (ascending || descending)) {
        final previous = dates[index - 1];
        if (value > previous) descending = false;
        if (value < previous) ascending = false;
        if (value == previous && (ascending || descending)) {
          final byId = _idCompare(ids, index - 1, index);
          if (byId > 0) ascending = false;
          if (byId < 0) descending = false;
        }
      }
      index++;
      value = 0;
      digits = 0;
    } else if (unit >= 48 && unit <= 57) {
      value = value * 10 + (unit - 48);
      digits++;
    } else {
      return null;
    }
  }
  if (index != count) return null;

  (int, String) recordAt(int i) =>
      (dates[i], ids.substring(i * 64, i * 64 + 64));
  if (ascending) {
    return [for (var i = 0; i < count; i++) recordAt(i)];
  }
  if (descending) {
    return [for (var i = count - 1; i >= 0; i--) recordAt(i)];
  }
  if (count >= 2048 && fits32) {
    var source = Int32List.fromList(List.generate(count, (i) => i));
    var target = Int32List(count);
    for (final shift in const [0, 8, 16, 24]) {
      final buckets = Int32List(256);
      for (var i = 0; i < count; i++) {
        buckets[(dates[source[i]] >> shift) & 0xff]++;
      }
      var sum = 0;
      for (var i = 0; i < 256; i++) {
        final bucket = buckets[i];
        buckets[i] = sum;
        sum += bucket;
      }
      for (var i = 0; i < count; i++) {
        final at = source[i];
        target[buckets[(dates[at] >> shift) & 0xff]++] = at;
      }
      final swap = source;
      source = target;
      target = swap;
    }
    // The radix passes are stable, so equal dates keep
    // walk order; order each equal-date group by id.
    var start = 0;
    while (start < count) {
      var end = start + 1;
      while (end < count && dates[source[end]] == dates[source[start]]) {
        end++;
      }
      if (end - start > 1) {
        final group = [for (var i = start; i < end; i++) source[i]];
        group.sort((a, b) => _idCompare(ids, a, b));
        for (var i = start; i < end; i++) {
          source[i] = group[i - start];
        }
      }
      start = end;
    }
    return [for (var i = 0; i < count; i++) recordAt(source[i])];
  }
  final records = [for (var i = 0; i < count; i++) recordAt(i)];
  records.sort((a, b) {
    final byDate = a.$1.compareTo(b.$1);
    return byDate != 0 ? byDate : a.$2.compareTo(b.$2);
  });
  return records;
}
