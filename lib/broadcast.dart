/// The `["EVENT",subId,event]` bytes for live broadcast: the
/// event is encoded only once and, for each distinct subId,
/// only the prefix is built, just as REQ already does with the
/// texts SQLite builds. Before, each distinct subId paid for
/// the whole `jsonEncode(['EVENT', subId, event.toJson()])`:
/// with 1,000 connections each with its own subId (the cap)
/// and a 2 KB event that was 31.4 ms of main thread per
/// broadcast event, 142 ms with 10 KB; with the prefix, 0.8
/// and 1.7 ms (external bench, median of 7
/// rounds). The UTF-8 bytes per subId are cached and shared
/// across connections: before, the text was cached but each
/// connection's pump ran its own `utf8.encode` of the same
/// text (about 27 ms per 1,000 encodings of 10 KB), so 90
/// subscribers with the same subId paid for the same encoding
/// 90 times per event (external bench).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'event.dart';
import 'ws_connection.dart' show frameHeaderLength;

/// `["EVENT","` as bytes, the fixed head of
/// [subscriptionEventPrefix].
const _eventPrefixHead = [
  0x5b,
  0x22,
  0x45,
  0x56,
  0x45,
  0x4e,
  0x54,
  0x22,
  0x2c,
  0x22
];

/// The `["EVENT",subId,` prefix bytes, byte for byte
/// `utf8.encode('["EVENT",${jsonEncode(subId)},')`. Paid
/// once per distinct subId in live broadcast and once per
/// REQ (handlers/req_handler.dart). A plain printable-ASCII
/// subId (the usual case: short names, UUIDs) is written
/// straight into the byte buffer, skipping the interpolated
/// string, `jsonEncode` and the `utf8.encode` re-scan;
/// anything needing an escape or UTF-8 (quotes, backslash,
/// controls, DEL, non-ASCII, lone surrogates) takes the
/// original path, so the bytes never change. Measured AOT
/// with alternating rounds (external bench):
/// a short subId went ~0.51 -> ~0.10 µs and a UUID
/// ~0.68 -> ~0.13 µs (test in test/broadcast_test.dart).
Uint8List subscriptionEventPrefix(String subId) {
  final out = Uint8List(subId.length + 12);
  out.setRange(0, _eventPrefixHead.length, _eventPrefixHead);
  for (var i = 0; i < subId.length; i++) {
    final c = subId.codeUnitAt(i);
    if (c < 0x20 || c >= 0x7f || c == 0x22 || c == 0x5c) {
      return utf8.encode('["EVENT",${jsonEncode(subId)},');
    }
    out[10 + i] = c;
  }
  out[subId.length + 10] = 0x22; // "
  out[subId.length + 11] = 0x2c; // ,
  return out;
}

/// `prefix + eventBytes + ]` in one pre-sized allocation,
/// instead of a `BytesBuilder(copy: false)` that then
/// consolidates its parts into a second buffer on
/// `takeBytes`. Paid per distinct subId in live broadcast
/// and per stored event sent in a REQ reply. Measured AOT
/// with alternating rounds (external bench),
/// prefix and assembly together: a ~450 B note went
/// ~0.75 -> ~0.18 µs, 2 KB ~0.85 -> ~0.29 µs and
/// 10 KB ~1.52 -> ~0.90 µs. The bytes are identical; the
/// result is a fresh list the caller owns.
Uint8List assembleEventMessage(Uint8List prefix, Uint8List eventBytes) {
  final out = Uint8List(prefix.length + eventBytes.length + 1);
  out.setRange(0, prefix.length, prefix);
  out.setRange(prefix.length, prefix.length + eventBytes.length, eventBytes);
  out[out.length - 1] = 0x5d; // ]
  return out;
}

/// [assembleEventMessage] in a buffer with
/// [frameHeaderLength] bytes of headroom in front, for
/// the REQ reply path: the output pump fills the
/// WebSocket header into the headroom and hands the
/// buffer to the socket, so each stored event is copied
/// once instead of twice (assembly, then frame copy in
/// ws_connection.dart). Returns the buffer and its
/// headroom length; the payload behind the headroom is
/// byte for byte [assembleEventMessage]. The buffer is
/// single-use (the pump mutates the headroom), unlike
/// the shared [EventTexts] bytes.
(Uint8List, int) assembleEventFrame(Uint8List prefix, Uint8List eventBytes) {
  final n = prefix.length + eventBytes.length + 1;
  final headroom = frameHeaderLength(n);
  final out = Uint8List(headroom + n);
  out.setRange(headroom, headroom + prefix.length, prefix);
  out.setRange(headroom + prefix.length, headroom + n - 1, eventBytes);
  out[out.length - 1] = 0x5d; // ]
  return (out, headroom);
}

/// Broadcast bytes for one event, one per subId, built only
/// once and reused on every connection that receives it. Do
/// not mutate the returned bytes: they are the same for every
/// subscriber with that subId.
class EventTexts {
  /// Creates the texts for [event]; nothing is encoded yet.
  EventTexts(this._event);

  final Event _event;

  /// Encoded only on the first delivery: if no subscription
  /// matches, the encoding is never paid for.
  Uint8List? _bytesJson;
  final _bySubId = <String, Uint8List>{};

  /// The UTF-8 bytes of `["EVENT",subId,event]`, counted by
  /// their length for the output queue (counting per
  /// subscriber would cost O(subscribers × size)). The first
  /// call for a subId builds and caches them; later calls
  /// reuse the same bytes.
  Uint8List bytesFor(String subId) => _bySubId.putIfAbsent(subId, () {
        var bytesJson = _bytesJson;
        if (bytesJson == null) {
          bytesJson = _bytesJson = _event.toJsonBytes();
        }
        return assembleEventMessage(subscriptionEventPrefix(subId), bytesJson);
      });
}
