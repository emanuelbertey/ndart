/// Per-connection output queue with real backpressure:
/// messages are queued here already as UTF-8 bytes and a
/// pump loop hands them to the connection
/// (ws_connection.dart), which waits for the socket to drain
/// every 256 KiB without flushing, so it stops pulling from
/// the queue when the client is not reading. That way
/// what is queued but undelivered can be counted and bounded;
/// writing straight to the socket without waiting for drain
/// would pile up without limit (see limits.dart,
/// maxOutputQueueBytes). Queueing bytes, not text: the cap is
/// in real bytes (a CJK character is 1 UTF-16 code unit and 3
/// bytes, an emoji 2 and 4; counting characters a slow
/// consumer piled up to about 3x the cap before being cut,
/// an external bench) and broadcast shares the same
/// bytes across subscribers with the same subId instead of
/// each pump encoding the same text (broadcast.dart,
/// an external bench).
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';
import 'ws_connection.dart';

/// Bounded per-connection output queue: see the library doc
/// above for why the pump and the byte cap exist.
class OutputQueue {
  /// Creates a queue capped at [byteCap] queued bytes;
  /// [onSaturate] runs once when the cap is exceeded.
  OutputQueue(this.byteCap, {required this.onSaturate});

  /// Cap on bytes queued but not yet handed to the socket.
  final int byteCap;

  /// Called once when the queue exceeds the cap: the client is
  /// not reading as fast as it is being broadcast to and has to
  /// be cut off.
  final void Function() onSaturate;

  // Each entry is the buffer plus its frame-header
  // headroom (0 for plain payload bytes the pump frames
  // by copying, >0 for a buffer assembled behind
  // headroom the pump fills in place; see
  // WsConnection.writeFramedTextFrame). Accounting is
  // payload bytes either way, so the cap is unchanged.
  final _queue = ListQueue<(Uint8List, int)>();
  var _bytes = 0;
  var _closed = false;
  Completer<void>? _hasData;
  final _drainWaits = <Completer<void>>[];
  Future<void>? _pump;

  /// Whether the queue is closed (saturated or shut down).
  bool get closed => _closed;

  /// Bytes currently queued but not yet handed to the socket.
  int get queuedBytes => _bytes;

  /// Starts the pump toward [ws]. The future is kept so callers
  /// can wait for what is queued to go out before closing.
  void pump(WsConnection ws) {
    _pump = _run(ws);
  }

  /// Completes when the pump started by [pump] finishes
  /// (already complete if the pump never started).
  Future<void> get pumpDone => _pump ?? Future<void>.value();

  /// Hands queued payloads to [ws] in order until the queue
  /// closes or the connection does. A direct loop instead of
  /// an `async*` generator feeding an `await for`: that pair
  /// paid about 0.4 us of microtask hops per outgoing
  /// message against about 0.04 us here, AOT, burst of
  /// 100,000 messages, median of 7 rounds
  /// (external bench). Same accounting (bytes leave
  /// [_bytes] when handed to the socket), same flush points
  /// (WsConnection.writeTextFrame) and same ending: a final
  /// flush only when the connection is still open.
  Future<void> _run(WsConnection ws) async {
    try {
      while (!_closed) {
        if (_queue.isEmpty) {
          _hasData = Completer<void>();
          await _hasData!.future;
          continue;
        }
        final (bytes, headroom) = _queue.removeFirst();
        _bytes -= bytes.length - headroom;
        _notifyDrain();
        if (ws.closed) break;
        final flush = headroom == 0
            ? ws.writeTextFrame(bytes)
            : ws.writeFramedTextFrame(bytes, headroom);
        if (flush != null) await flush;
      }
      if (!ws.closed) await ws.flushSocket();
    } catch (_) {
      // Socket cut mid-pump (flush broken pipe): end this
      // connection now so its slot and subscriptions are
      // freed; nobody else is affected.
      ws.destroy();
    }
  }

  /// Queues [text], encoding it to UTF-8 once; if the queue
  /// exceeds the cap, everything queued is dropped (freeing
  /// memory right away) and the saturation callback fires so
  /// the connection is cut. After closing, queueing is a no-op
  /// (and nothing is even encoded).
  void enqueue(String text) {
    if (_closed) return;
    enqueueBytes(utf8.encode(text));
  }

  /// Queues already-encoded [bytes], shared as-is with other
  /// queues when the same message goes to many subscribers
  /// (broadcast): do not mutate them. Same cap and cut as
  /// [enqueue].
  void enqueueBytes(Uint8List bytes) {
    if (_closed) return;
    _queue.add((bytes, 0));
    _bytes += bytes.length;
    _wake();
    if (_bytes > byteCap) {
      close();
      onSaturate();
    }
  }

  /// Queues a payload assembled behind [headroom] bytes
  /// of frame-header space (broadcast.dart
  /// assembleEventFrame), counted by its payload length
  /// like [enqueueBytes]. The buffer is single-use: the
  /// pump writes the header into the headroom.
  void enqueueFramed(Uint8List frame, int headroom) {
    if (_closed) return;
    _queue.add((frame, headroom));
    _bytes += frame.length - headroom;
    _wake();
    if (_bytes > byteCap) {
      close();
      onSaturate();
    }
  }

  /// Waits until what is queued drops to a quarter of the cap
  /// (or the queue closes): the large producer (REQ) sends in
  /// batches so a client that is reading does not look slow
  /// just because of the total size of its request.
  Future<void> waitForDrain() async {
    while (!_closed && _bytes > byteCap ~/ 4) {
      final wait = Completer<void>();
      _drainWaits.add(wait);
      await wait.future;
    }
  }

  /// Drops what is queued and ends the pump. What was already
  /// handed to the socket (bounded by the pump flush) stays
  /// until the client drains it or the ping cuts it off.
  void close() {
    if (_closed) return;
    _closed = true;
    _queue.clear();
    _bytes = 0;
    _wake();
    _notifyDrain();
  }

  void _wake() {
    final c = _hasData;
    _hasData = null;
    if (c != null && !c.isCompleted) c.complete();
  }

  void _notifyDrain() {
    if (_closed || _bytes <= byteCap ~/ 4) {
      for (final c in _drainWaits) {
        if (!c.isCompleted) c.complete();
      }
      _drainWaits.clear();
    }
  }
}
