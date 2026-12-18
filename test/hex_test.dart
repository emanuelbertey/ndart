/// Hex <-> bytes: minúscula/mayúscula, vacío, impar e inválido.
import 'package:ndart/hex.dart';
import 'package:test/test.dart';

void main() {
  test('hexToBytes y bytesToHex ida y vuelta', () {
    expect(hexToBytes(''), isEmpty);
    expect(hexToBytes('00ff10ab'), [0, 255, 16, 171]);
    expect(hexToBytes('00FF10AB'), [0, 255, 16, 171]);
    expect(bytesToHex([0, 255, 16, 171]), '00ff10ab');
    expect(hexToBytes('ab' * 32).length, 32);
  });

  test('largo impar descarta el último carácter', () {
    expect(hexToBytes('abc'), [171]);
  });

  test('carácter inválido: FormatException', () {
    expect(() => hexToBytes('zz'), throwsFormatException);
    expect(() => hexToBytes('0g'), throwsFormatException);
    expect(() => hexToBytes(' 0'), throwsFormatException);
    // No-ASCII: fuera de la tabla de nibbles, también inválido.
    expect(() => hexToBytes('0ñ'), throwsFormatException);
    expect(() => hexToBytes('ñ0'), throwsFormatException);
  });

  test('isLowercaseHex: largo exacto, solo 0-9a-f', () {
    expect(isLowercaseHex('0123456789abcdef' * 4, 64), isTrue);
    expect(isLowercaseHex('ab' * 64, 128), isTrue);
    expect(isLowercaseHex('', 0), isTrue);
    // Largo distinto, mayúsculas, no-hex y no-ASCII: false,
    // igual que el RegExp ^[0-9a-f]+$ con largo chequeado.
    expect(isLowercaseHex('ab' * 31, 64), isFalse);
    expect(isLowercaseHex('ab' * 33, 64), isFalse);
    expect(isLowercaseHex('AB' * 32, 64), isFalse);
    expect(isLowercaseHex('gh' * 32, 64), isFalse);
    expect(isLowercaseHex('añ' * 32, 64), isFalse);
    expect(isLowercaseHex('a ' * 32, 64), isFalse);
  });

  test('isLowercaseHex con largo propio: hex NEG de cualquier tamaño', () {
    // El handler NIP-77 valida con largo = h.length (y paridad
    // aparte): mismo resultado que el RegExp ^[0-9a-f]*$ anterior.
    bool valido(String h) => h.length.isEven && isLowercaseHex(h, h.length);
    expect(valido(''), isTrue);
    expect(valido('ab12' * 30000), isTrue);
    expect(valido('abc'), isFalse); // impar
    expect(valido('AB12'), isFalse); // mayúsculas
    expect(valido('${'ab12' * 29999}ab1Z'), isFalse); // inválido al final
    expect(valido('añ'), isFalse);
  });

  test('los 256 bytes ida y vuelta', () {
    final todos = [for (var i = 0; i < 256; i++) i];
    expect(hexToBytes(bytesToHex(todos)), todos);
    expect(bytesToHex(const []), '');
  });

  test('bytesToHex enmascara a byte, como siempre', () {
    // Fuera de 0..255 se conserva el byte bajo (tabla de
    // pares indexada por b & 0xff).
    expect(bytesToHex([256, 511, -1, -256]), '00ffff00');
    expect(
      bytesToHex([for (var i = 0; i < 256; i++) i]),
      [for (var i = 0; i < 256; i++) i.toRadixString(16).padLeft(2, '0')]
          .join(),
    );
  });
}
