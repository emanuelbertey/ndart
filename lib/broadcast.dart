/// The `["EVENT",subId,event]` bytes for live broadcast: the
/// event is encoded only once and, for each distinct subId,
/// only the prefix is built, just as REQ already does with the
/// texts SQLite builds. Before, each distinct subId paid for
/// the whole `jsonEncode(['EVENT', subId, event.toJson()])`:
/// with 1,000 connections each with its own subId (the cap)
/// and a 2 KB event that was 31.4 ms of main thread per
/// broadcast event, 142 ms with 10 KB; with the prefix, 0.8
/// and 1.7 ms (banco/bench_difusion_subids.dart, median of 7
/// rounds). The UTF-8 bytes per subId are cached and shared
/// across connections: before, the text was cached but each
/// connection's pump ran its own `utf8.encode` of the same
/// text (about 27 ms per 1,000 encodings of 10 KB), so 90
/// subscribers with the same subId paid for the same encoding
/// 90 times per event (banco/bench_difusion_utf8.py).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'event.dart';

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
  final _porSub = <String, Uint8List>{};

  /// The UTF-8 bytes of `["EVENT",subId,event]`, counted by
  /// their length for the output queue (counting per
  /// subscriber would cost O(subscribers × size)). The first
  /// call for a subId builds and caches them; later calls
  /// reuse the same bytes.
  Uint8List bytesFor(String subId) => _porSub.putIfAbsent(subId, () {
        var bytesJson = _bytesJson;
        if (bytesJson == null) {
          bytesJson = _bytesJson = utf8.encode(jsonEncode(_event.toJson()));
        }
        final prefijo = utf8.encode('["EVENT",${jsonEncode(subId)},');
        return (BytesBuilder(copy: false)
              ..add(prefijo)
              ..add(bytesJson)
              ..addByte(0x5D)) // ']'
            .takeBytes();
      });
}
