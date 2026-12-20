/// Minimal WS client for tests: message queue with waiting.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class WsClient {
  WsClient(this.ws) {
    ws.listen((data) {
      final message = jsonDecode(data as String) as List;
      if (_waits.isNotEmpty) {
        _waits.removeAt(0).complete(message);
      } else {
        _queue.add(message);
      }
    });
  }

  final WebSocket ws;
  final _queue = <List<dynamic>>[];
  final _waits = <Completer<List<dynamic>>>[];

  void send(List<dynamic> message) => ws.add(jsonEncode(message));

  Future<List<dynamic>> next() {
    if (_queue.isNotEmpty) return Future.value(_queue.removeAt(0));
    final c = Completer<List<dynamic>>();
    _waits.add(c);
    // 15 s: in the full suite, with shared CPU, pure-Dart
    // Schnorr signature can take over 5 s to respond.
    return c.future.timeout(const Duration(seconds: 15));
  }

  /// Like [next] but returns null if nothing arrives in
  /// [deadline], withdrawing the wait from the queue: a `.timeout()`
  /// over next() leaves the Completer queued and the next
  /// message completes it, getting lost for the test.
  Future<List<dynamic>?> nextWithTimeout(Duration timeout) async {
    if (_queue.isNotEmpty) return _queue.removeAt(0);
    final c = Completer<List<dynamic>>();
    _waits.add(c);
    try {
      return await c.future.timeout(timeout);
    } on TimeoutException {
      _waits.remove(c);
      return null;
    }
  }
}
