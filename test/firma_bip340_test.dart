/// Firma Schnorr BIP-340 contra los vectores oficiales
/// (bip-0340/test-vectors.csv, índices 0 y 1): derivación de
/// pública, firma exacta con aux_rand fijo y verificación.
import 'package:ndart/claves.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/verificar.dart';
import 'package:test/test.dart';

void main() {
  // index, secreta, pública, aux_rand, mensaje, firma
  final vectores = [
    (
      '0000000000000000000000000000000000000000000000000000000000000003',
      'f9308a019258c31049344f85f89d5229b531c845836f99b08601f113bce036f9',
      '0000000000000000000000000000000000000000000000000000000000000000',
      '0000000000000000000000000000000000000000000000000000000000000000',
      'e907831f80848d1069a5371b402410364bdf1c5f8307b0084c55f1ce2dca8215'
          '25f66a4a85ea8b71e482a74f382d2ce5ebeee8fdb2172f477df4900d310536c0',
    ),
    (
      'b7e151628aed2a6abf7158809cf4f3c762e7160f38b4da56a784d9045190cfef',
      'dff1d77f2a671c5f36183726db2341be58feae1da2deced843240f7b502ba659',
      '0000000000000000000000000000000000000000000000000000000000000001',
      '243f6a8885a308d313198a2e03707344a4093822299f31d0082efa98ec4e6c89',
      '6896bd60eeae296db48a229ff71dfe071bde413e6d43f917dc8dcf8c78de3341'
          '8906d11ac976abccb20b091292bff4ea897efcb639ea871cfa95f6de339e4b0a',
    ),
  ];

  test('vectores oficiales: pública, firma exacta y verificación', () {
    for (final (secreta, publica, aux, mensaje, firma) in vectores) {
      final claves = ClavesNostr.desdePrivada(secreta);
      expect(claves.publica, publica);
      expect(claves.firmar(hexABytes(mensaje), aux: hexABytes(aux)),
          firma);
      expect(verificarFirma(publica, hexABytes(mensaje), firma), isTrue);
      // Mensaje o firma tocados no verifican.
      final mensajeTocado = hexABytes(mensaje)..[0] ^= 1;
      expect(verificarFirma(publica, mensajeTocado, firma), isFalse);
      final firmaTocada =
          '${firma.substring(0, 127)}${firma[127] == '0' ? '1' : '0'}';
      expect(verificarFirma(publica, hexABytes(mensaje), firmaTocada),
          isFalse);
    }
  });
}
