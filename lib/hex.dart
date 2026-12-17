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

/// Bytes to lowercase hex, writing char codes directly
/// instead of mapping each byte through toRadixString.
String bytesToHex(List<int> bytes) {
  final units = Uint16List(bytes.length * 2);
  for (var i = 0; i < bytes.length; i++) {
    final b = bytes[i] & 0xff;
    units[i * 2] = _digits.codeUnitAt(b >> 4);
    units[i * 2 + 1] = _digits.codeUnitAt(b & 0xf);
  }
  return String.fromCharCodes(units);
}

/// Nibble per ASCII code unit; -1 if not a hex character.
final _nibbles = () {
  final table = Int8List(128)..fillRange(0, 128, -1);
  for (var c = 0x30; c <= 0x39; c++) {
    table[c] = c - 0x30; // 0-9
  }
  for (var c = 0x61; c <= 0x66; c++) {
    table[c] = c - 0x61 + 10; // a-f
  }
  for (var c = 0x41; c <= 0x46; c++) {
    table[c] = c - 0x41 + 10; // A-F
  }
  return table;
}();

/// Hex to bytes through a nibble table over codeUnitAt.
/// An odd length drops the last character, as before.
/// A non-hex character throws a [FormatException].
Uint8List hexToBytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    final high = hex.codeUnitAt(i * 2);
    final low = hex.codeUnitAt(i * 2 + 1);
    final highNibble = high < 128 ? _nibbles[high] : -1;
    final lowNibble = low < 128 ? _nibbles[low] : -1;
    if (highNibble < 0 || lowNibble < 0) {
      throw FormatException('carácter hex inválido: '
          '${String.fromCharCode(highNibble < 0 ? high : low)}');
    }
    out[i] = (highNibble << 4) | lowNibble;
  }
  return out;
}
