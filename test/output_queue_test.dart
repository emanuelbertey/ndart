// Output queue: the cap is in UTF-8 bytes, not in characters
// (banco/bench_cola_utf8.py measures the same with a slow
// Python consumer: counting characters accumulated ~3x the cap), and
// the shared broadcast bytes are counted by their
// length without re-encoding.
import 'dart:convert';
import 'dart:typed_data';

import 'package:ndart/broadcast.dart';
import 'package:ndart/output_queue.dart';
import 'package:ndart/ws_connection.dart';
import 'package:test/test.dart';

void main() {
  test('the queue saturates by UTF-8 bytes, not by characters', () {
    var saturated = false;
    final queue = OutputQueue(1000, onSaturate: () => saturated = true);
    // 400 CJK characters = 1,200 bytes: counting characters
    // (400 < 1,000) it never saturated.
    queue.enqueue('漢' * 400);
    expect(saturated, isTrue);
    expect(queue.closed, isTrue);
    expect(queue.queuedBytes, 0); // what was queued is discarded
  });

  test('shared bytes are counted by length and saturate the same', () {
    var saturated = false;
    final queue = OutputQueue(1000, onSaturate: () => saturated = true);
    final bytes = utf8.encode('漢' * 200); // 600 bytes
    queue.enqueueBytes(bytes);
    expect(saturated, isFalse);
    expect(queue.queuedBytes, 600);
    queue.enqueueBytes(bytes);
    expect(saturated, isTrue);
  });

  test('framed entries count payload bytes and pump the payload', () async {
    // A REQ event assembled behind frame-header headroom
    // (assembleEventFrame) is counted by payload length,
    // headroom excluded, and the pump hands the connection
    // exactly the assembled payload (remote connection
    // captures what would cross to the worker), at every
    // header-length tier.
    final prefix = subscriptionEventPrefix('sub-1');
    for (final size in [10, 200, 70000]) {
      final eventBytes = Uint8List.fromList(List.filled(size, 0x61));
      final expected = assembleEventMessage(prefix, eventBytes);
      final sent = <Uint8List>[];
      final ws = WsConnection.remote(
        onSendBytes: sent.add,
        onClose: (code, reason) {},
      );
      final queue = OutputQueue(1 << 20, onSaturate: () {});
      queue.enqueueFramed(
        assembleEventFrame(prefix, eventBytes).$1,
        assembleEventFrame(prefix, eventBytes).$2,
      );
      expect(queue.queuedBytes, expected.length);
      queue.pump(ws);
      await Future<void>.delayed(Duration.zero);
      expect(sent, hasLength(1));
      expect(sent.single, expected);
      expect(queue.queuedBytes, 0);
      queue.close();
    }
    // Saturation counts the payload, not the headroom:
    // payload 600 + headroom 4 fits a 602 cap.
    var saturated = false;
    final queue = OutputQueue(602, onSaturate: () => saturated = true);
    final (frame, headroom) = assembleEventFrame(
      prefix,
      Uint8List(600 - prefix.length - 1),
    );
    expect(headroom, 4);
    queue.enqueueFramed(frame, headroom);
    expect(saturated, isFalse);
    expect(queue.queuedBytes, 600);
  });

  test('after closing, queueing text and bytes is a no-op', () {
    final queue = OutputQueue(1000, onSaturate: () {});
    queue.close();
    queue.enqueue('漢' * 400);
    queue.enqueueBytes(Uint8List(2000));
    expect(queue.queuedBytes, 0);
  });
}
