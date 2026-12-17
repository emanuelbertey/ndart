/// Core of the Negentropy V1 binary protocol (NIP-77), with no
/// transport.
///
/// A message is the version byte 0x61 plus adjacent ranges
/// covering the whole space; each range is [bound, mode,
/// payload]:
/// - bound: an encoded timestamp varint (0 = infinity;
///   otherwise 1 + timestamp - previous bound timestamp)
///   plus a varint id-prefix length and the prefix. A record
///   (ts, id) is below the bound when ts < bound.ts, or
///   ts == bound.ts and its id prefix of that length is
///   lexicographically below the bound's.
/// - mode 0 Skip (no payload), 1 Fingerprint (16 bytes),
///   2 IdList (count varint plus 32-byte ids).
/// Varints are base-128, most significant group first: high
/// bit set on every byte but the last. The fingerprint is
/// the sum modulo 2^256 of the ids as little-endian integers,
/// serialized in 32 little-endian bytes, followed by the
/// count varint, SHA-256, first 16 bytes.
///
/// A [Negentropy] instance is one reconciliation session over
/// a fixed set of records (see [Negentropy.reset] to reuse
/// it). The Python mirror with the same semantics and test
/// vectors is banco/negentropy_proto.py.
library;

import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'hex.dart';

/// The Negentropy protocol version this core speaks (0x61).
const int versionNegentropy = 0x61;

/// A range whose fingerprint differs and that holds at most
/// this many local records is answered with an IdList instead
/// of being split further.
const int negentropyIdListThreshold = 16;

/// When a large range is split, it becomes at most this many
/// subranges, each with its own fingerprint.
const int negentropyBuckets = 16;

const int _modeSkip = 0;
const int _modeFingerprint = 1;
const int _modeIdList = 2;
const int _maxInt = 0x7fffffffffffffff;

/// One record to reconcile: a timestamp (created_at) plus a
/// 32-byte event id.
class NegentropyRecord {
  /// Creation time of the event, in Unix seconds.
  final int timestamp;

  /// The 32-byte event id.
  final Uint8List id;

  /// Creates a record from a [timestamp] and a 32-byte [id].
  NegentropyRecord(this.timestamp, this.id);

  /// Builds a record from a 64-character hex id, as stored.
  factory NegentropyRecord.hex(int timestamp, String idHex) {
    if (idHex.length != 64) {
      throw ArgumentError.value(idHex, 'idHex', 'debe tener 64 caracteres');
    }
    return NegentropyRecord(timestamp, hexToBytes(idHex));
  }
}

/// Encodes [n] as a base-128 varint, most significant group
/// first, with the high bit set on every byte but the last.
/// Throws [ArgumentError] when [n] is negative.
Uint8List encodeVarintNegentropy(int n) {
  if (n < 0) throw ArgumentError.value(n, 'n', 'varint negativo');
  final groups = <int>[n & 0x7f];
  var rest = n >> 7;
  while (rest != 0) {
    groups.add(rest & 0x7f);
    rest >>= 7;
  }
  final out = Uint8List(groups.length);
  for (var i = 0; i < groups.length; i++) {
    final g = groups[groups.length - 1 - i];
    out[i] = i < groups.length - 1 ? g | 0x80 : g;
  }
  return out;
}

/// The 16-byte Negentropy fingerprint of a set of ids: the
/// ids summed modulo 2^256 as little-endian integers, the sum
/// serialized in 32 little-endian bytes followed by the count
/// as a varint, hashed with SHA-256, first 16 bytes kept.
///
/// The modulo-2^256 sum runs in 8 32-bit limbs with carry,
/// not BigInt: building each id with 32 BigInt shifts/ors
/// and a 256-bit add cost ~208 ms per NEG-MSG over the
/// maximum 50,000-record set on the main thread
/// (banco/bench_neg_huella.py), and the rate limit allows
/// 20/s, so one connection repeating the opening message
/// saturated the relay. With limbs each id is 8 small-integer
/// adds and the result is identical (same vectors as the
/// Python mirror): NEG-MSG 207.9 -> 11.1 ms median in the
/// same bench.
Uint8List fingerprintNegentropy(Iterable<Uint8List> ids) {
  final sum = Uint32List(8);
  var count = 0;
  for (final id in ids) {
    count++;
    var carry = 0;
    for (var limb = 0; limb < 8; limb++) {
      final base = limb * 4;
      if (base >= id.length && carry == 0) break;
      var word = 0;
      for (var i = 3; i >= 0; i--) {
        final pos = base + i;
        word = (word << 8) | (pos < id.length ? id[pos] : 0);
      }
      final total = sum[limb] + word + carry;
      sum[limb] = total & 0xffffffff;
      carry = total >> 32;
    }
  }
  return _fingerprintOfSum(sum, count);
}

/// Serializes the modulo-2^256 sum (8 little-endian limbs)
/// plus the count varint and returns the first 16 bytes of
/// the SHA-256.
Uint8List _fingerprintOfSum(Uint32List sum, int count) {
  final varint = encodeVarintNegentropy(count);
  final data = Uint8List(32 + varint.length);
  for (var limb = 0; limb < 8; limb++) {
    final value = sum[limb];
    data[limb * 4] = value & 0xff;
    data[limb * 4 + 1] = (value >> 8) & 0xff;
    data[limb * 4 + 2] = (value >> 16) & 0xff;
    data[limb * 4 + 3] = (value >> 24) & 0xff;
  }
  data.setRange(32, data.length, varint);
  return Uint8List.fromList(sha256.convert(data).bytes.sublist(0, 16));
}

/// Upper bound of a range. A null [timestamp] is infinity.
class _Bound {
  final int? timestamp;
  final Uint8List prefix;

  _Bound(this.timestamp, [Uint8List? prefix]) : prefix = prefix ?? Uint8List(0);

  String get key => '${timestamp ?? -1}:${bytesToHex(prefix)}';

  /// Bound ordering: infinity last; at equal timestamps,
  /// lexicographic prefix (shorter first when it is a prefix).
  int compare(_Bound other) {
    final a = timestamp, b = other.timestamp;
    if (a == null || b == null) {
      if (a == b) return _compareBytes(prefix, other.prefix);
      return a == null ? 1 : -1;
    }
    if (a != b) return a.compareTo(b);
    return _compareBytes(prefix, other.prefix);
  }
}

int _compareBytes(List<int> a, List<int> b) {
  final n = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    if (a[i] != b[i]) return a[i].compareTo(b[i]);
  }
  return a.length.compareTo(b.length);
}

/// Bucket key of a 32-byte id: its first 8 bytes as an
/// integer. It only groups candidates; equality is always
/// confirmed with [_compareBytes], so a key collision (ids
/// sharing a prefix) does not change the semantics.
int _idKey(Uint8List id) {
  var key = 0;
  for (var i = 7; i >= 0; i--) {
    key = (key << 8) | id[i];
  }
  return key;
}

class _Reader {
  final Uint8List msg;
  int pos = 0;
  _Reader(this.msg);

  int readVarint() {
    var value = BigInt.zero;
    for (var i = 0; i < 10; i++) {
      if (pos >= msg.length) {
        throw const FormatException('mensaje truncado (varint)');
      }
      final b = msg[pos++];
      value = (value << 7) | BigInt.from(b & 0x7f);
      if (value > BigInt.from(_maxInt)) {
        throw const FormatException('varint demasiado grande');
      }
      if ((b & 0x80) == 0) return value.toInt();
    }
    throw const FormatException('varint demasiado largo');
  }

  Uint8List readBytes(int n, String que) {
    if (pos + n > msg.length) {
      throw FormatException('mensaje truncado ($que)');
    }
    final out = msg.sublist(pos, pos + n);
    pos += n;
    return out;
  }
}

/// A Negentropy V1 reconciliation session over a fixed set of
/// records. Create one per session; see [reset] to reuse
/// an instance with the same set.
class Negentropy {
  final List<NegentropyRecord> _items;

  /// Prefix sums of the ids: `_sums[i]` is the modulo-2^256
  /// sum of the ids in `_items[0..i)` in 8 32-bit limbs, so
  /// the fingerprint of any range [from, to) is a limb
  /// subtraction plus a small SHA-256, O(1) in the range size.
  /// Without this, each fingerprint summed every id in the
  /// range on the main thread: repeating the opening NEG-MSG
  /// over the maximum set (50,000) cost 11.6 ms per message,
  /// and varying the bound each message (~40,000 ids plus
  /// bucket splitting, which sums everything again) 9.1 ms,
  /// repeatable 20 times/s per connection
  /// (banco/bench_neg_huella.py); a per-range cache does not
  /// help because a varying bound never repeats a range.
  /// Building the sums costs one O(n) pass when the session
  /// is created (what the first fingerprint used to cost, and
  /// NEG-OPEN paid two: whole range plus buckets) and 32
  /// bytes per retained record, bounded by the per-connection
  /// record cap (limites.dart, maxRegistrosNegPorConexion).
  late final Uint32List _sumas;

  static Uint32List _prefixSums(List<NegentropyRecord> items) {
    final sums = Uint32List((items.length + 1) * 8);
    for (var i = 0; i < items.length; i++) {
      final id = items[i].id;
      final before = i * 8, now = (i + 1) * 8;
      var carry = 0;
      for (var limb = 0; limb < 8; limb++) {
        final base = limb * 4;
        final word = id[base] |
            (id[base + 1] << 8) |
            (id[base + 2] << 16) |
            (id[base + 3] << 24);
        final total = sums[before + limb] + word + carry;
        sums[now + limb] = total & 0xffffffff;
        carry = total >> 32;
      }
    }
    return sums;
  }

  /// Fingerprint of the [_items] range [from, to) in O(1):
  /// prefix-sum subtraction modulo 2^256 (borrow between
  /// limbs) plus the count.
  Uint8List _rangeFingerprint(int from, int to) {
    final sum = Uint32List(8);
    final a = from * 8, b = to * 8;
    var borrow = 0;
    for (var limb = 0; limb < 8; limb++) {
      final difference = _sumas[b + limb] - _sumas[a + limb] - borrow;
      sum[limb] = difference & 0xffffffff;
      borrow = difference < 0 ? 1 : 0;
    }
    return _fingerprintOfSum(sum, to - from);
  }

  /// Ranges (from->to) already sent as IdList in this session.
  /// If the peer returns its IdList for that range, it has
  /// already learned ours: we answer Skip and the range
  /// closes (otherwise always answering IdList would ping-pong
  /// forever, and always answering Skip would leave the peer
  /// without learning have/need).
  final Set<String> _sentIdLists = {};

  /// Sorts [records] by timestamp, then id, and drops exact
  /// duplicates. Throws [ArgumentError] on a negative timestamp
  /// or an id that is not 32 bytes.
  Negentropy(Iterable<NegentropyRecord> records) : _items = _prepare(records) {
    _sumas = _prefixSums(_items);
  }

  /// Records retained by this session, for the per-connection
  /// cap in limites.dart.
  int get recordCount => _items.length;

  static int _compareRecords(NegentropyRecord a, NegentropyRecord b) {
    final byTs = a.timestamp.compareTo(b.timestamp);
    return byTs != 0 ? byTs : _compareBytes(a.id, b.id);
  }

  static List<NegentropyRecord> _prepare(Iterable<NegentropyRecord> records) {
    final items = <NegentropyRecord>[];
    var sorted = true;
    for (final r in records) {
      if (r.timestamp < 0) {
        throw ArgumentError.value(r.timestamp, 'timestamp', 'negativo');
      }
      if (r.id.length != 32) {
        throw ArgumentError.value(r.id.length, 'id', 'debe tener 32 bytes');
      }
      final item = NegentropyRecord(r.timestamp, Uint8List.fromList(r.id));
      // The relay path already comes ORDER BY created_at, id
      // from SQLite: detecting that on the fly saves
      // re-sorting 50,000 records and the hex key set used to
      // deduplicate before (maximum NEG-OPEN 601.1 -> 174.2 ms
      // median with banco/bench_neg_huella.py, together with
      // the limb fingerprint and nibble-wise hexToBytes).
      // Unsorted input is still sorted as always.
      if (sorted && items.isNotEmpty && _compareRecords(items.last, item) > 0) {
        sorted = false;
      }
      items.add(item);
    }
    if (!sorted) items.sort(_compareRecords);
    // Exact duplicates: once sorted, they sit adjacent.
    var write = 0;
    for (var read = 0; read < items.length; read++) {
      if (write > 0 && _compareRecords(items[write - 1], items[read]) == 0) {
        continue;
      }
      items[write++] = items[read];
    }
    items.length = write;
    return items;
  }

  /// Number of records in the set.
  int get count => _items.length;

  /// Forgets the IdLists already sent, so the instance can be
  /// reused in another session with the same set. Normally one
  /// instance is created per session.
  void reset() => _sentIdLists.clear();

  /// The opening message: a single range up to infinity with
  /// the fingerprint of the whole set.
  Uint8List initiate() => _message(
      [(_Bound(null), _modeFingerprint, _rangeFingerprint(0, _items.length))]);

  /// Processes one message from the peer. Returns the reply to
  /// send (null when there is nothing more to say and
  /// reconciliation is done on this side), the ids we have
  /// that the peer lacks ([have], to upload to it) and the ids
  /// the peer has that we lack ([need], to request from it),
  /// as learned from this message. A version byte other than
  /// 0x61 is answered with the single byte 0x61 and empty
  /// have/need. A truncated message, an invalid mode or
  /// out-of-order bounds throw [FormatException].
  ({Uint8List? reply, List<Uint8List> have, List<Uint8List> need}) reconcile(
      List<int> message) {
    final msg = Uint8List.fromList(message);
    if (msg.isEmpty) {
      throw const FormatException('mensaje vacío');
    }
    if (msg[0] != versionNegentropy) {
      return (
        reply: Uint8List.fromList([versionNegentropy]),
        have: <Uint8List>[],
        need: <Uint8List>[]
      );
    }
    if (msg.length == 1) {
      return (reply: null, have: <Uint8List>[], need: <Uint8List>[]);
    }

    // Full parse before replying: an invalid message does
    // not leave the session half-way.
    final rangesIn = <(_Bound, _Bound, int, Object?)>[];
    final reader = _Reader(msg)..pos = 1;
    var prevBound = _Bound(0);
    var prevTs = 0;
    while (reader.pos < msg.length) {
      final delta = reader.readVarint();
      final int? boundTs;
      if (delta == 0) {
        boundTs = null;
      } else {
        if (delta - 1 > _maxInt - prevTs) {
          throw const FormatException('timestamp de bound demasiado grande');
        }
        boundTs = prevTs + delta - 1;
        prevTs = boundTs;
      }
      final prefixLength = reader.readVarint();
      if (prefixLength > 32) {
        throw const FormatException('prefijo de id demasiado largo');
      }
      final bound = _Bound(boundTs, reader.readBytes(prefixLength, 'prefijo'));
      if (bound.compare(prevBound) < 0) {
        throw const FormatException('bounds fuera de orden');
      }
      final mode = reader.readVarint();
      final Object? payload = switch (mode) {
        _modeSkip => null,
        _modeFingerprint => reader.readBytes(16, 'fingerprint'),
        _modeIdList => _readIdList(reader),
        _ => throw FormatException('modo inválido: $mode'),
      };
      rangesIn.add((prevBound, bound, mode, payload));
      prevBound = bound;
      if (boundTs == null && reader.pos < msg.length) {
        throw const FormatException('rangos después del bound infinito');
      }
    }
    if (rangesIn.last.$2.timestamp != null) {
      // NIP-77: without an infinity bound, an implicit Skip
      // is appended.
      rangesIn.add((prevBound, _Bound(null), _modeSkip, null));
    }

    final output = <(_Bound, int, Uint8List)>[];
    final have = <Uint8List>[];
    final need = <Uint8List>[];
    var allSkip = true;
    for (final (fromBound, bound, mode, payload) in rangesIn) {
      final from = _lowerBound(fromBound);
      final to = _lowerBound(bound);
      switch (mode) {
        case _modeSkip:
          output.add((bound, _modeSkip, Uint8List(0)));
        case _modeFingerprint:
          allSkip = false;
          if (_compareBytes(
                  _rangeFingerprint(from, to), payload as Uint8List) ==
              0) {
            output.add((bound, _modeSkip, Uint8List(0)));
          } else if (to - from <= negentropyIdListThreshold) {
            output.add((bound, _modeIdList, _payloadIdList(from, to)));
            _sentIdLists.add('${fromBound.key}->${bound.key}');
          } else {
            _split(from, to, bound, output);
          }
        case _modeIdList:
          allSkip = false;
          final theirs = payload as List<Uint8List>;
          // No hex, one pass: the range may cover all 50,000
          // local records against an IdList with a single
          // foreign id, and building both sides' hex sets
          // (each local id converted twice) cost 61.9 ms
          // median per repeated NEG-MSG on the main thread
          // (banco/bench_neg_idlist.dart; over WS,
          // banco/bench_neg_idlist.py), repeatable 20 times/s.
          // Their unique ids (first-appearance order, as need
          // always was) go into [_idKey] buckets and local ids
          // are probed against them: have is a local id that is
          // absent, need is theirs that no local id marked, and
          // the sets are equal exactly when this range added
          // neither have nor need. The same bench drops to
          // 6.2-7.2 ms median (nearly all of it copying the
          // 50,000 have ids the API returns).
          final unique = <Uint8List>[];
          final byKey = <int, List<int>>{};
          for (final id in theirs) {
            final bucket = byKey.putIfAbsent(_idKey(id), () => []);
            if (!bucket.any((j) => _compareBytes(unique[j], id) == 0)) {
              bucket.add(unique.length);
              unique.add(id);
            }
          }
          final marked = List<bool>.filled(unique.length, false);
          final haveBefore = have.length;
          final needBefore = need.length;
          for (var i = from; i < to; i++) {
            final id = _items[i].id;
            var matches = false;
            final bucket = byKey[_idKey(id)];
            if (bucket != null) {
              for (final j in bucket) {
                if (_compareBytes(unique[j], id) == 0) {
                  marked[j] = true;
                  matches = true;
                  break;
                }
              }
            }
            if (!matches) have.add(Uint8List.fromList(id));
          }
          for (var j = 0; j < unique.length; j++) {
            if (!marked[j]) need.add(Uint8List.fromList(unique[j]));
          }
          final key = '${fromBound.key}->${bound.key}';
          if (have.length == haveBefore && need.length == needBefore) {
            output.add((bound, _modeSkip, Uint8List(0)));
          } else if (_sentIdLists.contains(key)) {
            // We already sent our IdList for this range: the
            // peer has learned it; Skip closes the range.
            output.add((bound, _modeSkip, Uint8List(0)));
          } else {
            output.add((bound, _modeIdList, _payloadIdList(from, to)));
            _sentIdLists.add(key);
          }
      }
    }
    // If everything received was Skip, there is nothing to
    // answer. If there was a fingerprint/IdList, the reply
    // (even all Skip) tells the peer those ranges resolved.
    return (reply: allSkip ? null : _message(output), have: have, need: need);
  }

  List<Uint8List> _readIdList(_Reader reader) {
    final count = reader.readVarint();
    if (count > (reader.msg.length - reader.pos) ~/ 32) {
      throw const FormatException('mensaje truncado (idlist)');
    }
    return [for (var i = 0; i < count; i++) reader.readBytes(32, 'idlist')];
  }

  Uint8List _payloadIdList(int from, int to) {
    final out = BytesBuilder()..add(encodeVarintNegentropy(to - from));
    for (var i = from; i < to; i++) {
      out.add(_items[i].id);
    }
    return out.toBytes();
  }

  /// Splits [from, to) into subranges with fingerprints.
  void _split(int from, int to, _Bound finalBound,
      List<(_Bound, int, Uint8List)> output) {
    final n = to - from;
    final perBucket = (n + negentropyBuckets - 1) ~/ negentropyBuckets;
    var i = from;
    while (i < to) {
      final j = i + perBucket > to ? to : i + perBucket;
      final bound = j == to ? finalBound : _boundBetween(j);
      output.add((bound, _modeFingerprint, _rangeFingerprint(i, j)));
      i = j;
    }
  }

  /// Smallest bound separating _items[index - 1] from
  /// _items[index].
  _Bound _boundBetween(int index) {
    final prev = _items[index - 1];
    final current = _items[index];
    if (current.timestamp != prev.timestamp) return _Bound(current.timestamp);
    var i = 0;
    while (current.id[i] == prev.id[i]) {
      i++;
    }
    return _Bound(current.timestamp, current.id.sublist(0, i + 1));
  }

  /// First index whose record is >= [bound].
  int _lowerBound(_Bound bound) {
    var lo = 0, hi = _items.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      final r = _items[mid];
      final bts = bound.timestamp;
      final bool isLess;
      if (bts == null) {
        isLess = true;
      } else if (r.timestamp != bts) {
        isLess = r.timestamp < bts;
      } else {
        isLess =
            _compareBytes(r.id.sublist(0, bound.prefix.length), bound.prefix) <
                0;
      }
      if (isLess) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  Uint8List _message(List<(_Bound, int, Uint8List)> ranges) {
    final out = BytesBuilder()..addByte(versionNegentropy);
    var prevTs = 0;
    for (final (bound, mode, payload) in ranges) {
      final ts = bound.timestamp;
      if (ts == null) {
        out.add(encodeVarintNegentropy(0));
      } else {
        out.add(encodeVarintNegentropy(1 + ts - prevTs));
        prevTs = ts;
      }
      out.add(encodeVarintNegentropy(bound.prefix.length));
      out.add(bound.prefix);
      out.add(encodeVarintNegentropy(mode));
      out.add(payload);
    }
    return out.toBytes();
  }
}
