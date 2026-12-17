/// NIP-06: derivación básica de clave desde frase mnemónica
/// (BIP39 + BIP32, ruta `m/44'/1237'/<cuenta>'/0/0`, 1237 es el
/// coin type de Nostr en SLIP-44). Es librería del proyecto,
/// como 19/21/27/44/49: el relay nunca ve la frase ni deriva
/// claves ajenas. La spec lo marca `unrecommended` (preferir
/// un nsec suelto); se implementa para poder recuperar una
/// clave derivada así en otro cliente, no para recomendarlo.
///
/// Solo lista inglesa BIP39. La semilla BIP39 pide NFKD sobre
/// frase y passphrase: las palabras inglesas son ASCII (NFKD
/// es identidad) y la passphrase se asume ya en NFKD si trae
/// caracteres no ASCII; no se aplica NFKC porque compondría
/// distinto y daría otra semilla que el resto de billeteras.
///
/// NIP-06: basic key derivation from a mnemonic phrase
/// (BIP39 + BIP32, path `m/44'/1237'/account'/0/0`, where
/// 1237 is Nostr's coin type in SLIP-44). This is a project
/// library, like NIP-19/21/27/44/49: the relay never sees
/// the phrase and never derives other people's keys. The
/// spec marks it `unrecommended` (prefer a bare nsec); it
/// is implemented so a key derived this way can be
/// recovered in another client, not to recommend it.
///
/// English BIP39 word list only. The BIP39 seed asks for
/// NFKD on phrase and passphrase: English words are ASCII
/// (NFKD is the identity there) and the passphrase is
/// assumed to already be in NFKD if it carries non-ASCII
/// characters; NFKC is not applied because it would compose
/// differently and yield a different seed than other
/// wallets.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'curva.dart';
import 'hex.dart';
import 'palabras_bip39.dart';

final _palabras = palabrasBip39Texto.split(' ');
final _indice = {for (var i = 0; i < _palabras.length; i++) _palabras[i]: i};

/// Entropía de una frase válida: 12/15/18/21/24 palabras de la
/// lista inglesa, con el checksum BIP39 (primeros ENT/32 bits
/// de SHA256(entropía)) correcto. Frase con espacios de más o
/// palabra fuera de lista: FormatException.
///
/// Entropy of a valid phrase: 12/15/18/21/24 words from the
/// English list, with the correct BIP39 checksum (the
/// first ENT/32 bits of SHA256(entropy)). A phrase with
/// extra spaces or a word outside the list throws a
/// [FormatException].
Uint8List fraseAEntropia(String frase) {
  final palabras = frase.split(' ');
  if (!const {12, 15, 18, 21, 24}.contains(palabras.length)) {
    throw FormatException(
        'frase mnemónica: 12/15/18/21/24 palabras, van ${palabras.length}');
  }
  var bits = BigInt.zero;
  for (final palabra in palabras) {
    final i = _indice[palabra];
    if (i == null) {
      throw FormatException('palabra fuera de la lista BIP39: $palabra');
    }
    bits = (bits << 11) | BigInt.from(i);
  }
  final bitsChecksum = palabras.length * 11 ~/ 33;
  final bitsEntropia = palabras.length * 11 - bitsChecksum;
  final entropia = aBytes(bits >> bitsChecksum, bitsEntropia ~/ 8);
  final esperado = sha256.convert(entropia).bytes[0] >> (8 - bitsChecksum);
  if ((bits & BigInt.from((1 << bitsChecksum) - 1)).toInt() != esperado) {
    throw FormatException('frase mnemónica: checksum BIP39 no coincide');
  }
  return entropia;
}

/// Frase BIP39 de una entropía de 16/20/24/28/32 bytes.
///
/// BIP39 phrase for an entropy of 16/20/24/28/32 bytes.
String entropiaAFrase(List<int> entropia) {
  if (!const {16, 20, 24, 28, 32}.contains(entropia.length)) {
    throw ArgumentError('entropía BIP39: 16/20/24/28/32 bytes');
  }
  final bitsChecksum = entropia.length * 8 ~/ 32;
  final checksum = sha256.convert(entropia).bytes[0] >> (8 - bitsChecksum);
  var bits = (aEntero(entropia) << bitsChecksum) | BigInt.from(checksum);
  final total = (entropia.length * 8 + bitsChecksum) ~/ 11;
  final mascara = BigInt.from(0x7ff);
  final palabras = List<String>.filled(total, '');
  for (var i = total - 1; i >= 0; i--) {
    palabras[i] = _palabras[(bits & mascara).toInt()];
    bits >>= 11;
  }
  return palabras.join(' ');
}

/// Semilla BIP39 de 64 bytes: PBKDF2-HMAC-SHA512, 2048 rondas,
/// sal `mnemonic` + passphrase. No valida la frase: para
/// derivar una clave usá [derivarClaveNip06], que sí valida
/// palabras y checksum antes.
///
/// 64-byte BIP39 seed: PBKDF2-HMAC-SHA512, 2048 rounds,
/// salt `mnemonic` + passphrase. It does not validate the
/// phrase: to derive a key use [derivarClaveNip06], which
/// validates words and checksum first.
Uint8List semillaBip39(String frase, {String passphrase = ''}) {
  final clave = utf8.encode(frase);
  var u = Hmac(sha512, clave)
      .convert([...utf8.encode('mnemonic$passphrase'), 0, 0, 0, 1]).bytes;
  final salida = Uint8List.fromList(u);
  for (var ronda = 1; ronda < 2048; ronda++) {
    u = Hmac(sha512, clave).convert(u).bytes;
    for (var i = 0; i < 64; i++) {
      salida[i] ^= u[i];
    }
  }
  return salida;
}

/// Un nodo BIP32: clave privada y chain code de 32 bytes.
///
/// A BIP32 node: 32-byte private key and chain code.
typedef _Nodo = ({Uint8List privateKey, Uint8List cadena});

_Nodo _hijo(_Nodo padre, int indice) {
  final datos = indice >= 0x80000000
      ? [0, ...padre.privateKey, ...aBytes(BigInt.from(indice), 4)]
      : [
          ..._publicaComprimida(padre.privateKey),
          ...aBytes(BigInt.from(indice), 4),
        ];
  final i = Hmac(sha512, padre.cadena).convert(datos).bytes;
  final hija = (aEntero(i.sublist(0, 32)) + aEntero(padre.privateKey)) % n;
  if (hija == BigInt.zero || aEntero(i.sublist(0, 32)) >= n) {
    // BIP32 pide reintentar con el índice siguiente; con una
    // ruta fija eso cambiaría la clave en silencio, así que
    // se corta: probabilidad ~2^-128, no pasa en la práctica.
    // BIP32 asks to retry with the next index; with a fixed
    // path that would silently change the key, so it aborts
    // instead: probability ~2^-128, never happens in
    // practice.
    throw StateError('derivación BIP32 inválida en índice $indice');
  }
  return (
    privateKey: aBytes(hija),
    cadena: Uint8List.fromList(i.sublist(32)),
  );
}

Uint8List _publicaComprimida(Uint8List privateKey) {
  final punto = multiplicar(aEntero(privateKey), generador)!;
  return Uint8List.fromList(
      [punto.$2.isOdd ? 0x03 : 0x02, ...aBytes(punto.$1)]);
}

/// Clave Nostr de la frase por la ruta NIP-06
/// `m/44'/1237'/<cuenta>'/0/0`. Devuelve la privada derivada
/// tal cual (hex, como en los vectores de la spec) y la
/// pública x-only. Ojo: NostrKeys.fromPrivateKey puede negar
/// la privada para dejar y par; la pública es la misma.
///
/// Nostr key for the phrase along the NIP-06 path
/// `m/44'/1237'/account'/0/0`. Returns the derived private
/// key as-is (hex, as in the spec's test vectors) and the
/// x-only public key. Note: NostrKeys.fromPrivateKey may
/// negate the private key to make y even; the public key
/// stays the same.
({String privateKey, String publicKey}) derivarClaveNip06(String frase,
    {int cuenta = 0, String passphrase = ''}) {
  if (cuenta < 0 || cuenta >= 0x80000000) {
    throw ArgumentError('cuenta NIP-06 fuera de rango: $cuenta');
  }
  fraseAEntropia(
      frase); // valida palabras y checksum / validates words and checksum
  final maestra = Hmac(sha512, utf8.encode('Bitcoin seed'))
      .convert(semillaBip39(frase, passphrase: passphrase))
      .bytes;
  var nodo = (
    privateKey: Uint8List.fromList(maestra.sublist(0, 32)),
    cadena: Uint8List.fromList(maestra.sublist(32)),
  );
  for (final indice in [44, 1237, cuenta]) {
    nodo = _hijo(nodo, indice + 0x80000000);
  }
  nodo = _hijo(_hijo(nodo, 0), 0);
  final punto = multiplicar(aEntero(nodo.privateKey), generador)!;
  return (
    privateKey: bytesAHex(nodo.privateKey),
    publicKey: bytesAHex(aBytes(punto.$1)),
  );
}
