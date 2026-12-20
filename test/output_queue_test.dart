/// Output queue: the cap is in UTF-8 bytes, not in characters
/// (banco/bench_cola_utf8.py measures the same with a slow
/// Python consumer: counting characters accumulated ~3x the cap), and
/// the shared broadcast bytes are counted by their
/// length without re-encoding.
import 'dart:convert';
import 'dart:typed_data';

import 'package:ndart/output_queue.dart';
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

  test('after closing, queueing text and bytes is a no-op', () {
    final queue = OutputQueue(1000, onSaturate: () {});
    queue.close();
    queue.enqueue('漢' * 400);
    queue.enqueueBytes(Uint8List(2000));
    expect(queue.queuedBytes, 0);
  });
}
