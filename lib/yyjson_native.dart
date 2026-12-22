/// EVENT message parsing with yyjson (C) through FFI,
/// when the prebuilt native binary is bundled (the same
/// download + sha256 manifest as libsecp256k1, see
/// native_binaries.yaml and hook/build.dart). The C shim
/// (native/ndart_json.c) extracts the NIP-01 fields and
/// hands them back packed; Dart only decodes the strings,
/// it does not re-parse JSON.
///
/// Anything that is not a clean ["EVENT", {...}] — other
/// message types, malformed JSON, duplicate known keys,
/// wrong types, non-integer numbers, invalid escapes —
/// returns null here and the caller runs the original
/// Dart parse (jsonTooDeep + jsonDecode + Event.fromJson),
/// so every rejection keeps its exact current reason and
/// the relay works the same without the binary.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'event.dart';

@Native<
  Int32 Function(Pointer<Uint8>, Size, Pointer<Uint8>, Size, Pointer<Size>)
>(
  symbol: 'ndart_parse_event_message',
  assetId: 'package:ndart/secp256k1_native.dart',
)
external int _parseEventMessage(
  Pointer<Uint8> json,
  int len,
  Pointer<Uint8> out,
  int outCap,
  Pointer<Size> outLen,
);

bool? _available;
Pointer<Uint8>? _in;
int _inCap = 0;
Pointer<Uint8>? _out;
int _outCap = 0;
Pointer<Size>? _outLen;

Pointer<Uint8> _grow(Pointer<Uint8>? old, int cap) {
  if (old != null) calloc.free(old);
  return calloc<Uint8>(cap);
}

/// Parses [data] as an EVENT message in C. Returns the
/// event, or null when the native binary is unavailable
/// or the message is not a clean EVENT (caller falls back
/// to the Dart parse, which decides the exact outcome).
Event? nativeParseEventMessage(String data) {
  if (_available == false) return null;
  try {
    final bytes = utf8.encode(data);
    if (bytes.length > _inCap) {
      _inCap = bytes.length * 2;
      _in = _grow(_in, _inCap);
    }
    if (_outCap == 0) {
      _outCap = 8192;
      _out = _grow(_out, _outCap);
      _outLen = calloc<Size>();
    }
    _in!.asTypedList(bytes.length).setAll(0, bytes);
    var result = _parseEventMessage(
      _in!,
      bytes.length,
      _out!,
      _outCap,
      _outLen!,
    );
    if (result == -1) {
      _outCap = _outLen!.value;
      _out = _grow(_out, _outCap);
      result = _parseEventMessage(_in!, bytes.length, _out!, _outCap, _outLen!);
    }
    _available = true;
    if (result != 1) return null;
    return _unpack(_out!.asTypedList(_outLen!.value));
  } catch (_) {
    // No code asset (or it failed to load): Dart parse
    // from here on, never a crash.
    _available = false;
    return null;
  }
}

/// Whether the yyjson shim is present in this isolate.
bool get nativeJsonAvailable => _available ?? false;

Event _unpack(Uint8List packed) {
  final data = ByteData.sublistView(packed);
  var offset = 0;
  String readString() {
    final length = data.getUint32(offset, Endian.little);
    offset += 4;
    final value = utf8.decode(
      Uint8List.sublistView(packed, offset, offset + length),
    );
    offset += length;
    return value;
  }

  final id = readString();
  final pubkey = readString();
  final createdAt = data.getInt64(offset, Endian.little);
  offset += 8;
  final kind = data.getInt64(offset, Endian.little);
  offset += 8;
  final tagCount = data.getUint32(offset, Endian.little);
  offset += 4;
  final tags = List<List<String>>.filled(tagCount, const [], growable: true);
  for (var i = 0; i < tagCount; i++) {
    final itemCount = data.getUint32(offset, Endian.little);
    offset += 4;
    final tag = List<String>.filled(itemCount, '', growable: true);
    for (var k = 0; k < itemCount; k++) {
      tag[k] = readString();
    }
    tags[i] = tag;
  }
  final content = readString();
  final sig = readString();
  return Event(
    id: id,
    pubkey: pubkey,
    createdAt: createdAt,
    kind: kind,
    tags: tags,
    content: content,
    sig: sig,
  );
}
