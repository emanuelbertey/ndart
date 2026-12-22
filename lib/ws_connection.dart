/// Own WebSocket transport (RFC 6455, server only): the relay
/// does the framing itself instead of dart:io, because dart:io
/// assembles the whole message with no cap and only delivers it
/// complete — the maxMessage cap in limits.dart was checked on
/// the already inflated string, so a raw client sending
/// continuation frames without FIN (or a frame with a huge
/// declared length) piled up without limit in memory before any
/// rejection, and the rate limit never applies because no
/// complete message ever arrives. Here the declared length is
/// read in the frame header: if the assembled message would
/// pass [WsConnection.maxMessageBytes] the connection closes with
/// 1009 without reading the payload. The cap is in bytes and is
/// 3x maxMessage: a message passing the character cap in
/// relay.dart takes at most 3 UTF-8 bytes per UTF-16 code unit,
/// so no honest message is cut earlier than before and memory
/// per connection stays bounded by that cap plus one socket
/// chunk. No extensions are negotiated (no
/// permessage-deflate): a frame with RSV set is protocol error
/// 1002, as are an unmasked frame, a fragmented control frame,
/// a continuation with no open message, or text that is not
/// valid UTF-8 (1007).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'limits.dart'
    show TokenBucket, wsControlPerSecond, maxMessageFragments, wsControlBurst;

/// Fixed RFC 6455 handshake GUID for the accept value.
const _guid = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

/// Bytes written without flushing before waiting for drain in
/// [WsConnection.writeTextFrame]: bounds what the socket
/// buffer can pile up above the output queue
/// (output_queue.dart) without paying a flush per message.
const _flushThreshold = 256 * 1024;

/// Live input chunks before merging them into one (see the
/// `_chunks` comment in [WsConnection]).
const _chunkCap = 8192;

/// Header bytes a server frame for an [n]-byte payload
/// carries (RFC 6455 length tiers). Senders that assemble a
/// payload in a fresh buffer (broadcast.dart) leave this
/// much headroom so the pump can fill the header in place
/// instead of copying the payload into a second frame
/// buffer (see [WsConnection.writeFramedTextFrame]).
int frameHeaderLength(int n) => n < 126 ? 2 : (n <= 0xFFFF ? 4 : 10);

/// One accepted WebSocket connection, with a cap on the
/// assembled message and a periodic ping. Text messages arrive
/// as [String] on [messages]; binary ones as [Uint8List]
/// (relay.dart rejects those: Nostr is text).
class WsConnection {
  WsConnection._(
    Socket socket, {
    required this.maxMessageBytes,
    required Duration pingInterval,
  }) : _socket = socket,
       _onSendBytes = null,
       _onClose = null {
    socket.setOption(SocketOption.tcpNoDelay, true);
    _subscription = socket.listen(
      _onData,
      onDone: _onEnd,
      onError: (Object _) => _onEnd(),
    );
    // Write errors (broken pipe, reset by peer) do not throw
    // from add(): dart:io delivers them asynchronously on
    // socket.done, and with nobody listening that future
    // completes with an unhandled error that kills the
    // isolate — a subscriber vanishing mid-broadcast took
    // the whole relay down (2026-12-20 Magnitude fanout).
    // Listening here turns it into this connection ending,
    // nothing more.
    socket.done.then((_) {}, onError: (Object _) => _onEnd());
    // Periodic ping: with no pong within the interval the
    // socket is destroyed and the slot freed (see limits.dart,
    // wsPingInterval). A live client answers pong at protocol
    // level even when the app is idle.
    _ping = Timer.periodic(pingInterval, (_) {
      if (_closed) return;
      if (_pongPending) {
        destroy();
        return;
      }
      _pongPending = true;
      _writeFrame(0x9, const []);
    });
  }

  /// A connection whose socket lives in another isolate
  /// (ws_workers.dart): the main isolate keeps one of these
  /// per client a WS worker isolate accepted, so EVENT
  /// processing, gates and OK replies run against the same
  /// Session API as a local connection. Outgoing bytes go
  /// to [onSendBytes] (the worker enqueues them on the real
  /// connection's bounded queue); [close]/[destroy] report
  /// through [onClose]. It never receives messages: the
  /// worker forwards EVENTs explicitly.
  WsConnection.remote({
    required void Function(Uint8List bytes) onSendBytes,
    required void Function(int code, String reason) onClose,
  }) : maxMessageBytes = 0,
       _socket = null,
       _onSendBytes = onSendBytes,
       _onClose = onClose;

  /// Byte cap on the assembled message (see above).
  final int maxMessageBytes;

  final Socket? _socket;
  final void Function(Uint8List bytes)? _onSendBytes;
  final void Function(int code, String reason)? _onClose;
  final _messages = StreamController<dynamic>();
  StreamSubscription<Uint8List>? _subscription;
  Timer? _ping;
  var _pongPending = false;

  /// Token bucket for incoming control frames (ping/pong):
  /// without it a pipelined ping forced one pong per frame with
  /// no ceiling and no bounded queue (see limits.dart).
  final _controlBucket = TokenBucket(
    burst: wsControlBurst,
    perSecond: wsControlPerSecond,
  );

  /// True once closing starts (ours, the client's, or a
  /// protocol error): no messages are delivered and nothing is
  /// written beyond the close frame already sent.
  var _closed = false;
  var _endNotified = false;
  Timer? _destruction;

  // Input: unconsumed socket chunks, with the index of the
  // first live one and an offset inside it. The buffer is not
  // copied per chunk: a 1-byte drip against a 384 KiB message
  // would copy the accumulated bytes on every byte (quadratic
  // on the main thread). Nor is it consumed with removeAt(0):
  // that shifts the whole list per chunk and the same drip
  // made consumption quadratic when the frame completed
  // (measured with an external bench: a 96 KiB frame
  // 1 byte at a time, 34.6 s stall after the last byte and an
  // honest parallel GET dead by timeout). The index advances
  // and the list is compacted now and then; if live chunks
  // pass [_chunkCap] they merge into one, also bounding chunk
  // object memory (one per dripped byte).
  final _chunks = <Uint8List>[];
  var _firstChunk = 0;
  var _offset = 0;
  var _bufferedBytes = 0;

  // Fragmented message in progress: initial opcode (1 text,
  // 2 binary), accumulated parts, bytes and fragments. The
  // fragment count is also capped (maxMessageFragments): the
  // byte cap does not stop empty continuations, which are
  // still stored as a chunk in _parts.
  int? _fragmentedOpcode;
  final _parts = BytesBuilder(copy: false);
  var _fragmentedBytes = 0;
  var _messageFragments = 0;

  /// Complete messages from the client; closes when the
  /// connection ends by any path.
  Stream<dynamic> get messages => _messages.stream;

  /// Accepts the upgrade in [request] (already validated as
  /// an upgrade request by relay.dart) and returns the
  /// connection, or null if the handshake key is missing
  /// (answers 400; a wrong version answers 426). No extension
  /// or subprotocol is negotiated, as before with dart:io.
  static Future<WsConnection?> accept(
    HttpRequest request, {
    required int maxMessageBytes,
    required Duration pingInterval,
  }) async {
    // A client that cuts during the handshake makes every
    // step below fail with a socket error: that is a dead
    // connection (null), never an exception escaping into
    // the endpoint, where it would be unhandled.
    Socket? socket;
    try {
      final key = request.headers.value('sec-websocket-key');
      if (key == null || key.isEmpty) {
        request.response.statusCode = 400;
        await request.response.close();
        return null;
      }
      if (request.headers.value('sec-websocket-version') != '13') {
        request.response
          ..statusCode = 426
          ..headers.set('sec-websocket-version', '13');
        await request.response.close();
        return null;
      }
      final acceptValue = base64Encode(
        sha1.convert(utf8.encode('$key$_guid')).bytes,
      );
      socket = await request.response.detachSocket(writeHeaders: false);
      // The 101 write is where a cut client bites: write()
      // does not throw, dart:io delivers the failure
      // asynchronously (Windows errno 10053, connection
      // aborted), and unhandled it reached the WS worker's
      // error port as a stack trace per dead client. So
      // listen to socket.done before writing anything, and
      // await the flush inside this try: a dead peer fails
      // the flush here and accept returns null, instead of
      // registering a connection that is already gone. The
      // constructor listens to done again for the
      // connection's whole life; a future takes both.
      socket.done.then((_) {}, onError: (Object _) {});
      socket.add(
        utf8.encode(
          'HTTP/1.1 101 Switching Protocols\r\n'
          'Upgrade: websocket\r\n'
          'Connection: Upgrade\r\n'
          'Sec-WebSocket-Accept: $acceptValue\r\n'
          '\r\n',
        ),
      );
      await socket.flush();
      return WsConnection._(
        socket,
        maxMessageBytes: maxMessageBytes,
        pingInterval: pingInterval,
      );
    } catch (_) {
      socket?.destroy();
      return null;
    }
  }

  // --- Output -------------------------------------------------

  void _writeFrame(int opcode, List<int> payload) {
    if (_closed && opcode != 0x8) return;
    final n = payload.length;
    // Header and payload in one buffer: two `add` calls would
    // be two segments per message (tcpNoDelay is set). Built
    // in a single exact-size allocation instead of two
    // BytesBuilders consolidating into a second copy: every
    // outgoing message pays this (AOT: a ~450-byte event frame
    // ~0.28 -> ~0.07 us, an 80-byte OK ~0.20 -> ~0.03 us).
    final headerLength = frameHeaderLength(n);
    final frame = Uint8List(headerLength + n);
    _fillHeader(frame, opcode, n);
    frame.setRange(headerLength, headerLength + n, payload);
    try {
      _socket?.add(frame);
    } catch (_) {
      // Socket already destroyed: the end arrives via onDone/onError.
    }
  }

  /// Writes the [frameHeaderLength] header bytes for an
  /// [n]-byte [opcode] payload at the start of [frame],
  /// whose payload already sits right behind them.
  static void _fillHeader(Uint8List frame, int opcode, int n) {
    frame[0] = 0x80 | opcode;
    if (n < 126) {
      frame[1] = n;
    } else if (n <= 0xFFFF) {
      frame[1] = 126;
      frame[2] = n >> 8;
      frame[3] = n & 0xFF;
    } else {
      frame[1] = 127;
      for (var i = 0; i < 8; i++) {
        frame[2 + i] = (n >> (56 - 8 * i)) & 0xFF;
      }
    }
  }

  /// Whether closing has started (see [_closed]).
  bool get closed => _closed;

  /// Bytes handed to the socket since the last flush the
  /// output-queue pump waited on (see [writeTextFrame]).
  var _unflushed = 0;

  /// Writes [bytes] (already UTF-8, output_queue.dart) as one
  /// text frame for the output-queue pump. Returns the flush
  /// future to wait on when [_flushThreshold] bytes have piled
  /// up without draining, so the socket buffer does not grow
  /// above the bounded queue (with `add` and no flush, dart:io
  /// accumulates without limit; see output_queue.dart), or
  /// null when the pump may keep writing right away. The pump
  /// used to hand the payloads over through an `async*`
  /// generator and an `await for`, which cost about 0.4 us of
  /// microtask hops per outgoing message (every REQ event,
  /// every broadcast copy, every OK) against about 0.04 us
  /// for the direct loop, AOT, burst of 100,000 messages,
  /// median of 7 rounds (external bench). Same
  /// frames, same order, same flush points.
  Future<void>? writeTextFrame(Uint8List bytes) {
    final remote = _onSendBytes;
    if (remote != null) {
      if (!_closed) remote(bytes);
      return null;
    }
    _writeFrame(0x1, bytes);
    return _afterWrite(bytes.length);
  }

  /// Like [writeTextFrame] for a payload already assembled
  /// behind [headerLength] bytes of headroom in [frame]
  /// (broadcast.dart assembleEventFrame): the header is
  /// filled in place and the buffer handed to the socket
  /// as-is, so a stored event in a REQ reply is copied
  /// once (into the assembly) instead of twice (assembly,
  /// then frame). Splitting header and payload into two
  /// socket adds measured far worse (each add is its own
  /// buffered write: ~21-28 against ~8.4 us per ~900-byte
  /// message on loopback, AOT, flush every 256 KiB as
  /// here); the headroom buffer measured ~7.8-8.3 against
  /// ~8.4-8.7 for assemble-then-frame. On a remote
  /// connection the payload view is what crosses to the
  /// worker, which frames it there as before. [frame] is
  /// consumed: never reuse or share it.
  Future<void>? writeFramedTextFrame(Uint8List frame, int headerLength) {
    final n = frame.length - headerLength;
    final remote = _onSendBytes;
    if (remote != null) {
      if (!_closed) remote(Uint8List.sublistView(frame, headerLength));
      return null;
    }
    if (_closed) return null;
    _fillHeader(frame, 0x1, n);
    try {
      _socket?.add(frame);
    } catch (_) {
      // Socket already destroyed: the end arrives via onDone/onError.
    }
    return _afterWrite(n);
  }

  /// Flush accounting shared by the text-frame writers:
  /// the flush future to wait on once [_flushThreshold]
  /// bytes piled up, or null to keep writing.
  Future<void>? _afterWrite(int n) {
    _unflushed += n;
    if (_unflushed >= _flushThreshold) {
      _unflushed = 0;
      return _socket!.flush();
    }
    return null;
  }

  /// Flushes the socket; the output-queue pump calls it when
  /// it ends with the connection still open, as the old
  /// stream pump did.
  Future<void> flushSocket() => _socket?.flush() ?? Future<void>.value();

  /// Orderly close: sends the close frame with [code] and
  /// [reason], waits for it to go out (capped, so a slow
  /// consumer cannot stall it), and destroys the socket if the
  /// client does not close its side. Idempotent.
  Future<void> close([int code = 1000, String reason = '']) async {
    if (_closed) return;
    _closed = true;
    _ping?.cancel();
    final onClose = _onClose;
    if (onClose != null) {
      _notifyEnd();
      onClose(code, reason);
      return;
    }
    // Stop reading: if the client keeps flooding after close,
    // discarding chunk by chunk churns the heap (RSS +10 MiB
    // measured on the bench); paused, the TCP window closes
    // and it throttles itself until destruction.
    _subscription?.pause();
    final reasonBytes = utf8.encode(reason);
    final reasonLength = reasonBytes.length > 123 ? 123 : reasonBytes.length;
    final payload = Uint8List(2 + reasonLength)
      ..[0] = code >> 8
      ..[1] = code & 0xFF
      ..setRange(2, 2 + reasonLength, reasonBytes);
    _writeFrame(0x8, payload);
    _notifyEnd();
    try {
      await _socket!.flush().timeout(const Duration(seconds: 1));
      // FIN after the close: the client can read the code even
      // if it keeps sending; whatever arrives is discarded and
      // at 2 s it is destroyed anyway.
      await _socket.close().timeout(const Duration(seconds: 1));
    } catch (_) {}
    _scheduleDestruction();
  }

  /// Immediate cut with no closing handshake (ping without
  /// pong).
  void destroy() {
    if (_closed) {
      _socket?.destroy();
      return;
    }
    _closed = true;
    _ping?.cancel();
    _notifyEnd();
    final onClose = _onClose;
    if (onClose != null) {
      onClose(1008, 'destroyed');
      return;
    }
    _socket?.destroy();
  }

  void _scheduleDestruction() {
    _destruction ??= Timer(
      const Duration(seconds: 2),
      () => _socket?.destroy(),
    );
  }

  void _notifyEnd() {
    if (_endNotified) return;
    _endNotified = true;
    _messages.close();
  }

  void _onEnd() {
    _ping?.cancel();
    _destruction?.cancel();
    _closed = true;
    _notifyEnd();
    _socket?.destroy();
  }

  /// Marks a remote connection ended from the worker side
  /// (client disconnected there): no callback back.
  void remoteEnded() {
    _closed = true;
    _notifyEnd();
  }

  // --- Input --------------------------------------------------

  void _onData(Uint8List data) {
    if (_closed) return; // drain after close: discarded
    _chunks.add(data);
    _bufferedBytes += data.length;
    if (_chunks.length - _firstChunk > _chunkCap) _mergeChunks();
    _process();
  }

  /// Leaves everything unconsumed in a single chunk. It costs
  /// copying [_bufferedBytes] bytes, but only happens every
  /// [_chunkCap] new chunks, so a 1-byte drip stays cheap.
  void _mergeChunks() {
    final merged = Uint8List(_bufferedBytes);
    var written = 0;
    for (var i = _firstChunk; i < _chunks.length; i++) {
      final chunk = _chunks[i];
      final from = i == _firstChunk ? _offset : 0;
      merged.setRange(written, written + chunk.length - from, chunk, from);
      written += chunk.length - from;
    }
    _chunks
      ..clear()
      ..add(merged);
    _firstChunk = 0;
    _offset = 0;
  }

  /// The first [n] bytes without consuming them (small n: a
  /// frame header).
  Uint8List _peek(int n) {
    final out = Uint8List(n);
    var written = 0;
    var index = _firstChunk;
    var offset = _offset;
    while (written < n) {
      final chunk = _chunks[index];
      final take = chunk.length - offset < n - written
          ? chunk.length - offset
          : n - written;
      out.setRange(written, written + take, chunk, offset);
      written += take;
      index++;
      offset = 0;
    }
    return out;
  }

  /// Consumes and returns the first [n] bytes.
  Uint8List _consume(int n) {
    final out = _peek(n);
    _advance(n);
    return out;
  }

  /// Consumes the first [n] bytes without copying them (the
  /// frame header, already read in place by [_process]).
  void _advance(int n) {
    var remaining = n;
    while (remaining > 0) {
      final chunk = _chunks[_firstChunk];
      final available = chunk.length - _offset;
      if (available <= remaining) {
        remaining -= available;
        _firstChunk++;
        _offset = 0;
      } else {
        _offset += remaining;
        remaining = 0;
      }
    }
    _bufferedBytes -= n;
    if (_firstChunk == _chunks.length) {
      _chunks.clear();
      _firstChunk = 0;
    } else if (_firstChunk > 1024 && _firstChunk * 2 > _chunks.length) {
      _chunks.removeRange(0, _firstChunk);
      _firstChunk = 0;
    }
  }

  void _process() {
    while (!_closed) {
      if (_bufferedBytes < 2) return;
      // The header is read in place from the first chunk when
      // it holds it whole (the usual case: a frame arrives in
      // one socket chunk); _peek copies it only when it
      // straddles chunks. Before, every incoming frame paid
      // three header copies: _peek(2), _peek(headerLength)
      // and the _peek inside _consume(headerLength), whose
      // result was discarded (AOT: header path ~0.09 ->
      // ~0.045 us per frame).
      final chunk = _chunks[_firstChunk];
      final available = chunk.length - _offset;
      final int firstByte, secondByte;
      if (available >= 2) {
        firstByte = chunk[_offset];
        secondByte = chunk[_offset + 1];
      } else {
        final start = _peek(2);
        firstByte = start[0];
        secondByte = start[1];
      }
      final fin = firstByte & 0x80 != 0;
      final rsv = firstByte & 0x70;
      final opcode = firstByte & 0x0F;
      final masked = secondByte & 0x80 != 0;
      final length7 = secondByte & 0x7F;
      // Unmasked, RSV set, or a reserved opcode cuts right
      // away at 2 bytes: waiting for the full header of an
      // unmasked frame would wait for 4 mask bytes that never
      // come.
      if (!masked ||
          rsv != 0 ||
          (opcode >= 0x3 && opcode <= 0x7) ||
          opcode >= 0xB) {
        close(1002);
        return;
      }
      final headerLength =
          2 +
          (length7 == 126
              ? 2
              : length7 == 127
              ? 8
              : 0) +
          4;
      if (_bufferedBytes < headerLength) return;
      final Uint8List? header = available >= headerLength
          ? null
          : _peek(headerLength);
      int headerByte(int i) => header != null ? header[i] : chunk[_offset + i];
      var length = length7;
      var maskPos = 2;
      if (length7 == 126) {
        length = (headerByte(2) << 8) | headerByte(3);
        maskPos = 4;
      } else if (length7 == 127) {
        // The high bit of the 64-bit length must be 0
        // (RFC 6455); a length that does not fit the cap is
        // rejected here, without reading the payload.
        if (headerByte(2) & 0x80 != 0) {
          close(1002);
          return;
        }
        length = header != null
            ? ByteData.sublistView(header, 2, 10).getUint64(0)
            : ByteData.sublistView(
                chunk,
                _offset + 2,
                _offset + 10,
              ).getUint64(0);
        maskPos = 10;
      }
      final isControl = opcode >= 0x8;
      if (isControl && (!fin || length > 125)) {
        close(1002);
        return;
      }
      if (!isControl) {
        if (opcode == 0x0 && _fragmentedOpcode == null) {
          close(1002);
          return;
        }
        if (opcode != 0x0 && _fragmentedOpcode != null) {
          close(1002);
          return;
        }
        // The cap is decided from the declared length: a
        // payload that already overflows is neither awaited
        // nor buffered.
        if (_fragmentedBytes + length > maxMessageBytes) {
          close(1009);
          return;
        }
      }
      if (_bufferedBytes < headerLength + length) return; // payload missing
      // Mask bytes are taken before advancing: headerByte reads
      // through _offset, which _advance moves.
      final m0 = headerByte(maskPos);
      final m1 = headerByte(maskPos + 1);
      final m2 = headerByte(maskPos + 2);
      final m3 = headerByte(maskPos + 3);
      // When the whole payload sits in the first chunk at an
      // 8-aligned start (the usual case: a frame over 125 bytes
      // has an 8-byte header and arrives in one socket chunk),
      // it is unmasked in place through a view instead of
      // copied out first (AOT copy+unmask -> view+unmask:
      // ~450 bytes ~0.16 -> ~0.13 us, 2 KiB ~0.54 -> ~0.41 us,
      // 10 KiB ~2.4 -> ~1.6 us). Unaligned starts keep the
      // copy: unmasking a view byte by byte measured slower
      // than copying to an aligned list. Only a frame that
      // finishes its message (or a control frame) takes the
      // view, so no fragment retained in _parts keeps a whole
      // socket chunk alive; the payload region is consumed
      // either way and never re-read, and later frames in the
      // same chunk unmask only their own region.
      final payloadStart = _offset + headerLength;
      final Uint8List payload;
      if ((fin || isControl) &&
          payloadStart + length <= chunk.length &&
          (chunk.offsetInBytes + payloadStart) % 8 == 0) {
        payload = Uint8List.sublistView(
          chunk,
          payloadStart,
          payloadStart + length,
        );
        _advance(headerLength + length);
      } else {
        _advance(headerLength);
        payload = _consume(length);
      }
      _unmask(payload, m0, m1, m2, m3);
      _onFrame(fin, opcode, payload);
    }
  }

  /// Unmasks [payload] with the 4 mask bytes [m0]-[m3],
  /// 64 bits at a time: byte-by-byte XOR cost
  /// about 0.21 ms per 100 KB frame on the main thread (UTF-8
  /// decoding that frame costs about 0.01 ms), and the rate
  /// limit is only charged after decoding, so flooding with
  /// large frames paid it in full even though every message was
  /// rejected. The mask repeats every 4 bytes, so the 64-bit
  /// word is the same pattern twice; the word's byte order
  /// follows the host and the tail (under 8 bytes) goes byte by
  /// byte. [payload] comes from [_consume] (a fresh list at
  /// offset 0) or is an 8-aligned view into the socket chunk
  /// (see [_process]); if it were unaligned, this falls back
  /// to bytes.
  void _unmask(Uint8List payload, int m0, int m1, int m2, int m3) {
    var i = 0;
    if (payload.offsetInBytes % 8 == 0 && payload.length >= 8) {
      final m32 = Endian.host == Endian.little
          ? m0 | (m1 << 8) | (m2 << 16) | (m3 << 24)
          : (m0 << 24) | (m1 << 16) | (m2 << 8) | m3;
      final word = m32 | (m32 << 32);
      final words = Uint64List.view(
        payload.buffer,
        payload.offsetInBytes,
        payload.length ~/ 8,
      );
      for (var j = 0; j < words.length; j++) {
        words[j] ^= word;
      }
      i = words.length * 8;
    }
    final mask = [m0, m1, m2, m3];
    for (; i < payload.length; i++) {
      payload[i] ^= mask[i & 3];
    }
  }

  void _onFrame(bool fin, int opcode, Uint8List payload) {
    switch (opcode) {
      case 0x8: // close
        if (payload.length == 1) {
          close(1002);
          return;
        }
        var code = 1000;
        if (payload.length >= 2) {
          code = (payload[0] << 8) | payload[1];
          // Codes that cannot be sent in a close.
          if (code < 1000 || code == 1005 || code == 1006) {
            code = 1000;
          }
        }
        close(code);
      case 0x9: // ping: pong with the same payload
        if (!_controlBucket.allow()) {
          close(1008, 'control rate-limit');
          return;
        }
        _writeFrame(0xA, payload);
      case 0xA: // pong
        if (!_controlBucket.allow()) {
          close(1008, 'control rate-limit');
          return;
        }
        _pongPending = false;
      default: // text, binary or continuation
        if (++_messageFragments > maxMessageFragments) {
          close(1008, 'demasiados fragmentos');
          return;
        }
        // The usual case, a whole text message in one frame
        // with no fragmented message in progress, decodes the
        // payload directly instead of adding it to _parts and
        // copying it back out with takeBytes (AOT: 80 bytes
        // ~0.076 -> ~0.033 us, ~450 bytes ~0.125 -> ~0.085 us,
        // 2 KiB ~0.262 -> ~0.219 us). Same fragment cap above,
        // same byte cap before the payload was read, same
        // 1007 on invalid UTF-8. Binary keeps the copy: the
        // payload may be a view into a socket chunk, and the
        // bytes handed out must not pin it.
        if (fin &&
            opcode == 0x1 &&
            _fragmentedOpcode == null &&
            _parts.isEmpty) {
          _messageFragments = 0;
          final String text;
          try {
            text = utf8.decode(payload);
          } on FormatException {
            close(1007);
            return;
          }
          _messages.add(text);
          return;
        }
        if (opcode != 0x0) _fragmentedOpcode = opcode;
        _parts.add(payload);
        _fragmentedBytes += payload.length;
        if (!fin) return;
        final messageOpcode = _fragmentedOpcode!;
        final bytes = _parts.takeBytes();
        _fragmentedOpcode = null;
        _fragmentedBytes = 0;
        _messageFragments = 0;
        if (messageOpcode == 0x1) {
          final String text;
          try {
            text = utf8.decode(bytes);
          } on FormatException {
            close(1007);
            return;
          }
          _messages.add(text);
        } else {
          _messages.add(bytes);
        }
    }
  }
}
