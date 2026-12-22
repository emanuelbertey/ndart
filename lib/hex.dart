/// Hex to bytes and back conversion.
library;

import 'dart:typed_data';

const _digits = '0123456789abcdef';

/// Whether [s] is exactly [length] lowercase hex characters
/// (0-9, a-f). Hand-written scan without RegExp: event
/// validation runs it over the id, pubkey and sig of every
/// EVENT on the main thread. Uppercase is rejected: NIP-01
/// requires lowercase hex.
bool isLowercaseHex(String s, int length) {
  if (s.length != length) return false;
  for (var i = 0; i < length; i++) {
    final c = s.codeUnitAt(i);
    if (!((c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66))) {
      return false;
    }
  }
  return true;
}

/// Char-code pair per byte value: `_pairs[b * 2]` and
/// `_pairs[b * 2 + 1]` are the two lowercase hex digits.
final _pairs = () {
  final table = Uint8List(512);
  for (var b = 0; b < 256; b++) {
    table[b * 2] = _digits.codeUnitAt(b >> 4);
    table[b * 2 + 1] = _digits.codeUnitAt(b & 0xf);
  }
  return table;
}();

/// Bytes to lowercase hex, writing char codes directly
/// instead of mapping each byte through toRadixString.
/// The codes go in a [Uint8List], not a `Uint16List`:
/// `String.fromCharCodes` over bytes builds a one-byte
/// string, and with the pair table above that measured
/// ~0.80 -> ~0.31 µs at 32 bytes and ~1.51 -> ~0.61 µs
/// at 64 (the signature size), AOT, alternating rounds
/// (external bench). Values are masked to a
/// byte, as before.
String bytesToHex(List<int> bytes) {
  final units = Uint8List(bytes.length * 2);
  for (var i = 0; i < bytes.length; i++) {
    final b = (bytes[i] & 0xff) * 2;
    units[i * 2] = _pairs[b];
    units[i * 2 + 1] = _pairs[b + 1];
  }
  return String.fromCharCodes(units);
}

/// Hex to bytes by arithmetic, no nibble table: for a
/// validated hex character `c`, `(c & 0xf) + (c >> 6) * 9`
/// is its nibble ('0'-'9' keep their low bits, 'a'-'f' and
/// 'A'-'F' add 9). The table version paid two bounds checks
/// and two table loads per byte; this measured ~0.23 ->
/// ~0.15 us at 64 characters (id/pubkey) and ~0.44 ->
/// ~0.30 us at 128 (sig), AOT, alternating rounds
/// (external bench). An odd length drops the last
/// character, as before. A non-hex character throws a
/// [FormatException] naming the first invalid one.
Uint8List hexToBytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    final high = hex.codeUnitAt(i * 2);
    final low = hex.codeUnitAt(i * 2 + 1);
    final highOk =
        (high >= 0x30 && high <= 0x39) ||
        (high >= 0x61 && high <= 0x66) ||
        (high >= 0x41 && high <= 0x46);
    final lowOk =
        (low >= 0x30 && low <= 0x39) ||
        (low >= 0x61 && low <= 0x66) ||
        (low >= 0x41 && low <= 0x46);
    if (!highOk || !lowOk) {
      throw FormatException(
        'carácter hex inválido: '
        '${String.fromCharCode(!highOk ? high : low)}',
      );
    }
    out[i] =
        (((high & 0xf) + (high >> 6) * 9) << 4) |
        ((low & 0xf) + (low >> 6) * 9);
  }
  return out;
}
