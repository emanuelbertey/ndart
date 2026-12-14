/// Hex <-> bytes: minúscula/mayúscula, vacío, impar e inválido.
import 'package:ndart/hex.dart';
import 'package:test/test.dart';

void main() {
  test('hexABytes y bytesAHex ida y vuelta', () {
    expect(hexABytes(''), isEmpty);
    expect(hexABytes('00ff10ab'), [0, 255, 16, 171]);
    expect(hexABytes('00FF10AB'), [0, 255, 16, 171]);
    expect(bytesAHex([0, 255, 16, 171]), '00ff10ab');
    expect(hexABytes('ab' * 32).length, 32);
  });

  test('largo impar descarta el último carácter', () {
    expect(hexABytes('abc'), [171]);
  });

  test('carácter inválido: FormatException', () {
    expect(() => hexABytes('zz'), throwsFormatException);
    expect(() => hexABytes('0g'), throwsFormatException);
    expect(() => hexABytes(' 0'), throwsFormatException);
    // No-ASCII: fuera de la tabla de nibbles, también inválido.
    expect(() => hexABytes('0ñ'), throwsFormatException);
    expect(() => hexABytes('ñ0'), throwsFormatException);
  });

  test('esHexMinuscula: largo exacto, solo 0-9a-f', () {
    expect(esHexMinuscula('0123456789abcdef' * 4, 64), isTrue);
    expect(esHexMinuscula('ab' * 64, 128), isTrue);
    expect(esHexMinuscula('', 0), isTrue);
    // Largo distinto, mayúsculas, no-hex y no-ASCII: false,
    // igual que el RegExp ^[0-9a-f]+$ con largo chequeado.
    expect(esHexMinuscula('ab' * 31, 64), isFalse);
    expect(esHexMinuscula('ab' * 33, 64), isFalse);
    expect(esHexMinuscula('AB' * 32, 64), isFalse);
    expect(esHexMinuscula('gh' * 32, 64), isFalse);
    expect(esHexMinuscula('añ' * 32, 64), isFalse);
    expect(esHexMinuscula('a ' * 32, 64), isFalse);
  });

  test('esHexMinuscula con largo propio: hex NEG de cualquier tamaño', () {
    // El handler NIP-77 valida con largo = h.length (y paridad
    // aparte): mismo resultado que el RegExp ^[0-9a-f]*$ anterior.
    bool valido(String h) => h.length.isEven && esHexMinuscula(h, h.length);
    expect(valido(''), isTrue);
    expect(valido('ab12' * 30000), isTrue);
    expect(valido('abc'), isFalse); // impar
    expect(valido('AB12'), isFalse); // mayúsculas
    expect(valido('${'ab12' * 29999}ab1Z'), isFalse); // inválido al final
    expect(valido('añ'), isFalse);
  });

  test('los 256 bytes ida y vuelta', () {
    final todos = [for (var i = 0; i < 256; i++) i];
    expect(hexABytes(bytesAHex(todos)), todos);
    expect(bytesAHex(const []), '');
  });
}
