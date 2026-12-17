/// NIP-09 deletion request: a kind 5 event with `e` tags
/// (event ids) and `a` tags (kind:pubkey:d coordinates of
/// replaceable/addressable events). This library only
/// parses; applying the deletion is the store's job.
library;

import 'event.dart';
import 'hex.dart';

/// The `kind:pubkey:d` coordinate from an `a` tag.
class Coordinate {
  ///  /// Creates the coordinate from its three parsed parts.
  const Coordinate(this.kind, this.pubkey, this.d);

  ///  /// Kind of the targeted event.
  final int kind;

  ///  /// Pubkey of the targeted event's author, in hex.
  final String pubkey;

  ///  /// The `d` tag value (may be empty and may contain `:`).
  final String d;

  ///  /// Whether the kind is replaceable: 0, 3, or 10000 to
  /// 19999.
  bool get isReplaceable =>
      kind == 0 || kind == 3 || (kind >= 10000 && kind < 20000);

  ///  /// Whether the kind is addressable: 30000 to 39999.
  bool get isAddressable => kind >= 30000 && kind < 40000;

  ///  /// For replaceable kinds the `d` does not identify the
  /// event, so it is normalized to empty; only addressable
  /// kinds keep it.
  String get normalizedD => isAddressable ? d : '';
}

/// A parsed deletion request: the ids and coordinates to
/// delete.
class Deletion {
  ///  /// Creates the request from the already parsed lists.
  Deletion(this.ids, this.coordinates);

  ///  /// Event ids from the well-formed `e` tags.
  final List<String> ids;

  ///  /// Coordinates from the well-formed `a` tags, with
  /// duplicates removed.
  final List<Coordinate> coordinates;

  // No RegExp per tag (hex.dart, isLowercaseHex): the hex64
  // hasMatch cost about 5 µs per tag, and a kind 5 can carry
  // 1,200 `a`/`e` tags in one message -- about 6 ms of main
  // thread just validating hex, on every duplicate
  // re-publication.

  /// Parses the deletion request from a kind 5 [e] event.
  /// Malformed tags are ignored, as in rust-nostr, and so
  /// is an `e` tag pointing at the kind 5 event itself.
  /// Repeated coordinates are deduplicated (by kind,
  /// pubkey, and normalized `d`, in first-appearance
  /// order): applying the deletion paid a tombstone upsert
  /// plus a candidate lookup per copy, and a kind 5 with
  /// 1,200 copies of the same coordinate took 13.0 ms per
  /// OK on every duplicate re-publication -- which skips
  /// Schnorr but re-applies the deletion -- versus 5.2 ms
  /// deduplicated (banco/bench_borrado_coords.py). The
  /// semantics are set-like: one copy's tombstone and
  /// candidates are every copy's.
  factory Deletion.fromEvent(Event e) {
    final ids = <String>[];
    final coordinates = <Coordinate>[];
    final seen = <(int, String, String)>{};
    for (final t in e.tags) {
      if (t.length < 2) continue;
      if (t[0] == 'e' && isLowercaseHex(t[1], 64) && t[1] != e.id) {
        ids.add(t[1]);
      } else if (t[0] == 'a') {
        final c = _coordinate(t[1]);
        if (c != null && seen.add((c.kind, c.pubkey, c.normalizedD))) {
          coordinates.add(c);
        }
      }
    }
    return Deletion(ids, coordinates);
  }

  static Coordinate? _coordinate(String value) {
    final i1 = value.indexOf(':');
    if (i1 <= 0) return null;
    final i2 = value.indexOf(':', i1 + 1);
    if (i2 < 0) return null;
    final kind = int.tryParse(value.substring(0, i1));
    final pubkey = value.substring(i1 + 1, i2);
    if (kind == null || kind < 0 || kind > 65535) return null;
    if (!isLowercaseHex(pubkey, 64)) return null;
    // The d may contain ':'; everything after it is its.
    return Coordinate(kind, pubkey, value.substring(i2 + 1));
  }
}
