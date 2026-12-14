/// NIP-44 v2 contra los vectores oficiales de la spec
/// (referencia/nips/44.md): clave de conversación, payload
/// exacto, prefijo extendido de 6 bytes y rechazos. Es librería
/// de cliente; el relay no cifra DM ajenos.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:ndart/hex.dart';
import 'package:ndart/nip44.dart';
import 'package:test/test.dart';

import 'ayuda_relay.dart';

void main() {
  // sec1 = 1, sec2 = 2; pub2 = x de 2·G, pub1 = x de G.
  const sec1 =
      '0000000000000000000000000000000000000000000000000000000000000001';
  const sec2 =
      '0000000000000000000000000000000000000000000000000000000000000002';
  const pub1 =
      '79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798';
  const pub2 =
      'c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5';
  const conversacionHex =
      'c41c775356fd92eadc63ff5a0dc1da211b268cbea22316767095b2871ea1412d';
  final conversacion = hexABytes(conversacionHex);
  final nonceUno = [...List.filled(31, 0), 1];

  test('clave de conversación oficial y simétrica', () {
    expect(bytesAHex(claveConversacionNip44(sec1, pub2)),
        conversacionHex);
    expect(bytesAHex(claveConversacionNip44(sec2, pub1)),
        conversacionHex);
  });

  test('payload oficial exacto y vuelta', () {
    final payload = cifrarNip44('a', conversacion, nonce: nonceUno);
    expect(
        payload,
        'AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABee0G5VSK0/9YypIObAt'
        'DKfYEAjD35uVkHyB0F4DwrcNaCXlCWZKaArsGrY6M9wnuTMxWfp1RTN9Xga8no'
        '+kF5Vsb');
    expect(descifrarNip44(payload, conversacion), 'a');
  });

  test('ida y vuelta entre dos claves, unicode y bordes de relleno',
      () {
    for (final texto in [
      'hola, ¿tomamos mate? 🧉',
      'x' * 32,
      'x' * 33,
      'x' * 255,
      'x' * 256,
      'x' * 257,
      'x' * 1000,
    ]) {
      final payload = cifrarParaNip44(texto, sec1, pub2);
      expect(descifrarDeNip44(payload, sec2, pub1), texto);
    }
    // Nonce aleatorio: dos cifrados del mismo texto difieren.
    expect(cifrarParaNip44('hola', sec1, pub2),
        isNot(cifrarParaNip44('hola', sec1, pub2)));
  });

  test('largo de relleno según la spec', () {
    expect(largoRellenoNip44(1), 32);
    expect(largoRellenoNip44(32), 32);
    expect(largoRellenoNip44(33), 64);
    expect(largoRellenoNip44(256), 256);
    expect(largoRellenoNip44(257), 320);
    expect(largoRellenoNip44(65535), 65536);
    expect(largoRellenoNip44(65536), 65536);
    expect(largoRellenoNip44(65537), 81920);
  });

  test('prefijo extendido: sha256 del payload oficial', () {
    // Tabla de la spec: 'a' repetida, misma conversación y nonce.
    final casos = {
      65535:
          '6d8c2810d1e870fbaa1f0a0937126cca837a15f9260e27060c331d70a3c0bc84',
      65536:
          'b7b4edb36ba92e267d322d56d9aebc22e7fa96ff52e3c12adc07f07a43cbc616',
      65537:
          'eeb7c7c5373894ea2c1547cfd3ccb15d5a0b2d619da852e5c79df792dcc9e435',
    };
    for (final caso in casos.entries) {
      final texto = 'a' * caso.key;
      final payload = cifrarNip44(texto, conversacion, nonce: nonceUno);
      expect(sha256.convert(utf8.encode(payload)).toString(), caso.value,
          reason: 'largo ${caso.key}');
      expect(descifrarNip44(payload, conversacion), texto);
    }
  });

  test('rechazos: vacío, versión, MAC, clave y pubkey inválida', () {
    expect(() => cifrarNip44('', conversacion), throwsArgumentError);
    expect(() => descifrarNip44('#loquesea', conversacion),
        throwsFormatException);
    expect(() => descifrarNip44('Ag==', conversacion),
        throwsFormatException);
    final payload = cifrarNip44('secreto', conversacion);
    final crudo = base64.decode(payload);
    crudo[40] ^= 1; // tocar el cifrado rompe el MAC
    expect(() => descifrarNip44(base64.encode(crudo), conversacion),
        throwsFormatException);
    final otra = claveConversacionNip44(sec1, pub1);
    expect(() => descifrarNip44(payload, otra), throwsFormatException);
    final versionMala = base64.decode(payload)..[0] = 3;
    expect(
        () => descifrarNip44(base64.encode(versionMala), conversacion),
        throwsFormatException);
    expect(
        () => claveConversacionNip44(
            sec1,
            'ffffffffffffffffffffffffffffffffffffffffffffffffffffffff'
            'ffffffff'),
        throwsFormatException);
    expect(
        () => claveConversacionNip44(
            '00000000000000000000000000000000000000000000000000000000'
            '00000000',
            pub2),
        throwsFormatException);
  });

  test('NIP-11 declara 44', () async {
    final t = await levantar();
    expect((await t.info11())['supported_nips'], contains(44));
    await t.cerrar();
  });
}
