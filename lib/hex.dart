/// Conversión hex <-> bytes.
///
/// Hex to bytes and back conversion.
library;

import 'dart:typed_data';

const _digitos = '0123456789abcdef';

/// ¿[s] son exactamente [largo] caracteres hex en minúscula
/// (0-9, a-f)? Escaneo manual sin RegExp: validateWithoutSignature lo
/// corre sobre id/pubkey/sig de cada EVENT en el hilo
/// principal y crear el RegExp + 3 hasMatch costaba ~5,7 µs
/// por evento, la mitad de validar una nota corta (medido con
/// banco/bench_validar.dart: 11,4 -> 5,7 µs/op; el rechazo por
/// sig no-hex, 3,08 -> 0,17 µs). Mayúsculas no: NIP-01 pide
/// hex minúscula y aceptar A-F cambiaría la semántica.
///
/// Whether [s] is exactly [largo] lowercase hex characters
/// (0-9, a-f). Hand-written scan without RegExp: event
/// validation runs it over the id, pubkey and sig of every
/// EVENT on the main thread. Uppercase is rejected: NIP-01
/// requires lowercase hex.
bool esHexMinuscula(String s, int largo) {
  if (s.length != largo) return false;
  for (var i = 0; i < largo; i++) {
    final c = s.codeUnitAt(i);
    if (!((c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66))) {
      return false;
    }
  }
  return true;
}

/// Bytes a hex minúscula. Antes era map + toRadixString +
/// padLeft + join por byte (~5,9 µs por id de 32 bytes): corre
/// x50.000 cuando un NEG-MSG IdList arma el set hex de todo el
/// rango propio, y en cada respuesta NEG-MSG. Con char codes
/// directos baja ~12x (banco/bench_neg_open.dart).
///
/// Bytes to lowercase hex, writing char codes directly
/// instead of mapping each byte through toRadixString.
String bytesAHex(List<int> bytes) {
  final unidades = Uint16List(bytes.length * 2);
  for (var i = 0; i < bytes.length; i++) {
    final b = bytes[i] & 0xff;
    unidades[i * 2] = _digitos.codeUnitAt(b >> 4);
    unidades[i * 2 + 1] = _digitos.codeUnitAt(b & 0xf);
  }
  return String.fromCharCodes(unidades);
}

/// Nibble por code unit ASCII; -1 si no es carácter hex.
/// Nibble per ASCII code unit; -1 if not a hex character.
final _nibbles = () {
  final tabla = Int8List(128)..fillRange(0, 128, -1);
  for (var c = 0x30; c <= 0x39; c++) {
    tabla[c] = c - 0x30; // 0-9
  }
  for (var c = 0x61; c <= 0x66; c++) {
    tabla[c] = c - 0x61 + 10; // a-f
  }
  for (var c = 0x41; c <= 0x46; c++) {
    tabla[c] = c - 0x41 + 10; // A-F
  }
  return tabla;
}();

/// Hex a bytes por tabla de nibbles sobre codeUnitAt: antes
/// alocaba la lista codeUnits entera y ramificaba por carácter
/// (~0,9-2 µs por id de 64), y esto corre por cada id de un
/// NEG-OPEN (50.000 ids en el hilo principal) y en cada
/// verificación de firma. Con tabla baja ~7x
/// (banco/bench_neg_open.dart). Largo impar: el último
/// carácter se descarta, como antes. Carácter no hex:
/// FormatException, como antes.
///
/// Hex to bytes through a nibble table over codeUnitAt.
/// An odd length drops the last character, as before.
/// A non-hex character throws a [FormatException].
Uint8List hexABytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    final alto = hex.codeUnitAt(i * 2);
    final bajo = hex.codeUnitAt(i * 2 + 1);
    final nAlto = alto < 128 ? _nibbles[alto] : -1;
    final nBajo = bajo < 128 ? _nibbles[bajo] : -1;
    if (nAlto < 0 || nBajo < 0) {
      throw FormatException('carácter hex inválido: '
          '${String.fromCharCode(nAlto < 0 ? alto : bajo)}');
    }
    out[i] = (nAlto << 4) | nBajo;
  }
  return out;
}
