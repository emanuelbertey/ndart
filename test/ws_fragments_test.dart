/// Own WS transport (lib/ws_connection.dart): the message
/// cap is decided in the frame header, not after
/// assembling without limit as dart:io did (measured with
/// banco/bench_fragmentos_ws.py: 30 MiB fragmented without FIN
/// raised RSS +40 MiB without cutoff). Raw socket: a normal WS
/// client cannot send these frames.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ndart/keys.dart';
import 'package:ndart/relay_config.dart';
import 'package:ndart/event.dart';
import 'package:test/test.dart';

import 'relay_helper.dart';

/// Client frame (masked unless asked otherwise).
Uint8List frame(
  bool end,
  int opcode,
  List<int> payload, {
  bool mask = true,
  int? declaredLength,
}) {
  final maskBytes = [1, 2, 3, 4];
  final length = declaredLength ?? payload.length;
  final output = BytesBuilder()..addByte((end ? 0x80 : 0) | opcode);
  final bitMaskBytes = mask ? 0x80 : 0;
  if (length < 126) {
    output.addByte(bitMaskBytes | length);
  } else if (length <= 0xFFFF) {
    output.add([bitMaskBytes | 126, length >> 8, length & 0xFF]);
  } else {
    final data = ByteData(8)..setUint64(0, length);
    output
      ..addByte(bitMaskBytes | 127)
      ..add(data.buffer.asUint8List());
  }
  if (mask) {
    output
      ..add(maskBytes)
      ..add([
        for (var i = 0; i < payload.length; i++) payload[i] ^ maskBytes[i & 3],
      ]);
  } else {
    output.add(payload);
  }
  return output.takeBytes();
}

/// Raw connection with handshake done and reading frames from the
/// relay (without mask, as the server sends).
class Raw {
  Raw(this.socket, this._rest);
  final Socket socket;
  Uint8List _rest;
  final _waits = <Completer<void>>[];

  static Future<Raw> connect(
    int port, {
    List<int> afterHandshake = const [],
  }) async {
    final socket = await Socket.connect('127.0.0.1', port);
    final key = base64Encode(List.generate(16, (i) => i));
    socket.write(
      'GET / HTTP/1.1\r\nHost: 127.0.0.1:$port\r\n'
      'Upgrade: websocket\r\nConnection: Upgrade\r\n'
      'Sec-WebSocket-Key: $key\r\nSec-WebSocket-Version: 13\r\n\r\n',
    );
    if (afterHandshake.isNotEmpty) socket.add(afterHandshake);
    final raw = Raw(socket, Uint8List(0));
    socket.listen((data) {
      raw._rest = Uint8List.fromList([...raw._rest, ...data]);
      for (final wait in raw._waits) {
        if (!wait.isCompleted) wait.complete();
      }
      raw._waits.clear();
    }, onError: (_) {});
    // Wait for the 101 and discard the HTTP header.
    while (true) {
      final text = latin1.decode(raw._rest, allowInvalid: true);
      final end = text.indexOf('\r\n\r\n');
      if (end >= 0) {
        expect(text.substring(0, end), contains('101'));
        raw._rest = raw._rest.sublist(end + 4);
        return raw;
      }
      await raw._waitData();
    }
  }

  Future<void> _waitData() {
    final wait = Completer<void>();
    _waits.add(wait);
    return wait.future.timeout(const Duration(seconds: 5));
  }

  /// Next relay frame: (opcode, payload).
  Future<(int, Uint8List)> nextFrame() async {
    while (true) {
      if (_rest.length >= 2) {
        final opcode = _rest[0] & 0x0F;
        var length = _rest[1] & 0x7F;
        var header = 2;
        if (length == 126 && _rest.length >= 4) {
          length = (_rest[2] << 8) | _rest[3];
          header = 4;
        } else if (length == 127 && _rest.length >= 10) {
          length = ByteData.sublistView(_rest, 2, 10).getUint64(0);
          header = 10;
        }
        if (length < 126 || _rest.length >= header) {
          if (_rest.length >= header + length) {
            final payload = _rest.sublist(header, header + length);
            _rest = _rest.sublist(header + length);
            return (opcode, payload);
          }
        }
      }
      await _waitData();
    }
  }

  Future<int> codeClose() async {
    final (opcode, payload) = await nextFrame();
    expect(opcode, 0x8, reason: 'close frame expected');
    return (payload[0] << 8) | payload[1];
  }
}

void main() {
  // Small maxMessage: the assembled bytes cap is 3x.
  late RelayTest rt;
  setUp(
    () async => rt = await start(config: const RelayConfig(maxMessage: 1024)),
  );
  tearDown(() => rt.close());

  test('legitimate fragmented message is assembled and answered', () async {
    final raw = await Raw.connect(rt.port);
    final req = utf8.encode('["REQ","s1",{"kinds":[1]}]');
    raw.socket
      ..add(frame(false, 1, req.sublist(0, 10)))
      ..add(frame(false, 0, req.sublist(10, 20)))
      ..add(frame(true, 0, req.sublist(20)));
    final (opcode, payload) = await raw.nextFrame();
    expect(opcode, 1);
    expect(jsonDecode(utf8.decode(payload))[0], 'EOSE');
    raw.socket.destroy();
  });

  test('handshake and first frame in the same send are not lost', () async {
    final req = utf8.encode('["REQ","s1",{"kinds":[1]}]');
    final raw = await Raw.connect(rt.port, afterHandshake: frame(true, 1, req));
    final (opcode, payload) = await raw.nextFrame();
    expect(opcode, 1);
    expect(jsonDecode(utf8.decode(payload))[0], 'EOSE');
    raw.socket.destroy();
  });

  test('fragmented passing the bytes cap: close 1009', () async {
    final raw = await Raw.connect(rt.port);
    // 2,000 + 2,000 bytes > 3 x 1,024: the second frame already
    // exceeds by its header, without waiting for it to end.
    raw.socket
      ..add(frame(false, 1, List.filled(2000, 0x61)))
      ..add(frame(false, 0, List.filled(2000, 0x61)));
    expect(await raw.codeClose(), 1009);
    raw.socket.destroy();
  });

  test('flood of empty continuations: close 1008', () async {
    // Regression: the bytes cap does not stop 0-byte
    // continuations, which still stay as a chunk in the assembler:
    // 10 million raised RSS +534 MiB without cutoff
    // (banco/bench_fragmentos_vacios.py). Now the fragment count
    // per message has a cap (limits.dart).
    final raw = await Raw.connect(rt.port);
    final flood = BytesBuilder()..add(frame(false, 1, const []));
    for (var i = 0; i < 5000; i++) {
      flood.add(frame(false, 0, const []));
    }
    raw.socket.add(flood.takeBytes());
    expect(await raw.codeClose(), 1008);
    raw.socket.destroy();
    // And an honest fragmented message still gets in.
    final client = await rt.connect();
    client.send([
      'REQ',
      'vivo',
      {
        'kinds': [1],
        'limit': 1,
      },
    ]);
    expect((await client.next())[0], 'EOSE');
    await client.ws.close();
  });

  test(
    'single frame with giant declared length: 1009 without payload',
    () async {
      final raw = await Raw.connect(rt.port);
      raw.socket.add(frame(true, 1, const [0x61], declaredLength: 1 << 30));
      expect(await raw.codeClose(), 1009);
      raw.socket.destroy();
    },
  );

  test('frame without mask: close 1002', () async {
    final raw = await Raw.connect(rt.port);
    raw.socket.add(frame(true, 1, utf8.encode('[]'), mask: false));
    expect(await raw.codeClose(), 1002);
    raw.socket.destroy();
  });

  test('ping is answered pong with the same payload', () async {
    final raw = await Raw.connect(rt.port);
    raw.socket.add(frame(true, 0x9, utf8.encode('hola')));
    final (opcode, payload) = await raw.nextFrame();
    expect(opcode, 0xA);
    expect(utf8.decode(payload), 'hola');
    raw.socket.destroy();
  });

  test('ping flood: bounded pongs and close 1008', () async {
    // Regression: the rate limit is per text message, so
    // 200,000 pipelined pings received 200,000 pongs
    // (58,670/s, banco/bench_ping_ws.py) outside the bounded output
    // queue. Now the control bucket
    // (limits.dart) cuts with 1008 past the burst.
    final raw = await Raw.connect(rt.port);
    final flood = BytesBuilder();
    for (var i = 0; i < 200; i++) {
      flood.add(frame(true, 0x9, const []));
    }
    raw.socket.add(flood.takeBytes());
    var pongs = 0;
    while (true) {
      final (opcode, payload) = await raw.nextFrame();
      if (opcode == 0x8) {
        expect((payload[0] << 8) | payload[1], 1008);
        break;
      }
      expect(opcode, 0xA);
      pongs++;
    }
    expect(pongs, lessThanOrEqualTo(20));
    raw.socket.destroy();
    // And an honest client stays served after the cutoff.
    final client = await rt.connect();
    client.send([
      'REQ',
      'vivo',
      {
        'kinds': [1],
        'limit': 1,
      },
    ]);
    expect((await client.next())[0], 'EOSE');
    await client.ws.close();
  });

  test('1-byte drip: assembled without stalling the relay', () async {
    // Regression: consuming chunks with removeAt(0) made
    // consumption quadratic (bench_goteo_ws.py: 96 KiB 1 byte
    // at a time, 34.6 s stall). Large cap so the 40,000-byte
    // frame gets in and gathers thousands of chunks.
    final large = await start(config: const RelayConfig(maxMessage: 131072));
    try {
      final raw = await Raw.connect(large.port);
      final data = frame(true, 1, List.filled(40000, 0x61));
      for (var i = 0; i < data.length; i++) {
        raw.socket.add([data[i]]);
        await raw.socket.flush();
      }
      final clock = Stopwatch()..start();
      final (opcode, payload) = await raw.nextFrame();
      clock.stop();
      expect(opcode, 1); // NOTICE for invalid JSON
      expect(jsonDecode(utf8.decode(payload))[0], 'NOTICE');
      expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
      raw.socket.destroy();
    } finally {
      await large.close();
    }
  });

  test('exact unmasking at word-boundary lengths', () async {
    // Unmasking goes by 64-bit words with a byte-by-byte
    // tail (ws_connection.dart): a non-repetitive pattern in the
    // unknown type comes back in the NOTICE and must arrive
    // identical at every length, above all crossing multiples of
    // 4 and 8.
    final raw = await Raw.connect(rt.port);
    for (final length in [...List.generate(21, (i) => i), 60, 61]) {
      final type = List.generate(
        length,
        (i) => String.fromCharCode(97 + i % 26),
      ).join();
      raw.socket.add(frame(true, 1, utf8.encode('["$type"]')));
      final (opcode, payload) = await raw.nextFrame();
      expect(opcode, 1, reason: 'length $length');
      final message = jsonDecode(utf8.decode(payload)) as List;
      expect(message[0], 'NOTICE', reason: 'length $length');
      expect(message[1], contains(type), reason: 'length $length');
    }
    raw.socket.destroy();
    // Large length: a signed EVENT with 5,001-character
    // pattern content only gives OK if every unmasked byte
    // is exact (the hash covers all content).
    final large = await start(config: const RelayConfig(maxMessage: 131072));
    try {
      final rawLarge = await Raw.connect(large.port);
      final content = List.generate(
        5001,
        (i) => String.fromCharCode(97 + i % 26),
      ).join();
      final event = Event.create(
        NostrKeys.generate(),
        kind: 1,
        content: content,
      );
      rawLarge.socket.add(
        frame(true, 1, utf8.encode(jsonEncode(['EVENT', event.toJson()]))),
      );
      final (opcode, payload) = await rawLarge.nextFrame();
      expect(opcode, 1);
      final ok = jsonDecode(utf8.decode(payload)) as List;
      expect(ok[0], 'OK');
      expect(ok[1], event.id);
      expect(ok[2], isTrue);
      rawLarge.socket.destroy();
    } finally {
      await large.close();
    }
  });

  test('after the abuse, an honest client stays served', () async {
    final raw = await Raw.connect(rt.port);
    raw.socket.add(frame(false, 1, List.filled(4000, 0x61)));
    expect(await raw.codeClose(), 1009);
    raw.socket.destroy();
    final client = await rt.connect();
    client.send([
      'REQ',
      's1',
      {
        'kinds': [1],
      },
    ]);
    expect((await client.next())[0], 'EOSE');
    await client.ws.close();
  });
}
