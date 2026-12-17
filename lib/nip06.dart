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
import 'bip39_words.dart';

final _palabras = bip39WordsText.split(' ');
final _indice = {for (var i = 0; i < _palabras.length; i++) _palabras[i]: i};

/// Entropy of a valid phrase: 12/15/18/21/24 words from the
/// English list, with the correct BIP39 checksum (the
/// first ENT/32 bits of SHA256(entropy)). A phrase with
/// extra spaces or a word outside the list throws a
/// [FormatException].
Uint8List mnemonicToEntropy(String mnemonic) {
  final palabras = mnemonic.split(' ');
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
  final entropy = aBytes(bits >> bitsChecksum, bitsEntropia ~/ 8);
  final esperado = sha256.convert(entropy).bytes[0] >> (8 - bitsChecksum);
  if ((bits & BigInt.from((1 << bitsChecksum) - 1)).toInt() != esperado) {
    throw FormatException('frase mnemónica: checksum BIP39 no coincide');
  }
  return entropy;
}

/// BIP39 phrase for an entropy of 16/20/24/28/32 bytes.
String entropyToMnemonic(List<int> entropy) {
  if (!const {16, 20, 24, 28, 32}.contains(entropy.length)) {
    throw ArgumentError('entropía BIP39: 16/20/24/28/32 bytes');
  }
  final bitsChecksum = entropy.length * 8 ~/ 32;
  final checksum = sha256.convert(entropy).bytes[0] >> (8 - bitsChecksum);
  var bits = (aEntero(entropy) << bitsChecksum) | BigInt.from(checksum);
  final total = (entropy.length * 8 + bitsChecksum) ~/ 11;
  final mascara = BigInt.from(0x7ff);
  final palabras = List<String>.filled(total, '');
  for (var i = total - 1; i >= 0; i--) {
    palabras[i] = _palabras[(bits & mascara).toInt()];
    bits >>= 11;
  }
  return palabras.join(' ');
}

/// 64-byte BIP39 seed: PBKDF2-HMAC-SHA512, 2048 rounds,
/// salt `mnemonic` + passphrase. It does not validate the
/// phrase: to derive a key use [deriveNip06Key], which
/// validates words and checksum first.
Uint8List bip39Seed(String mnemonic, {String passphrase = ''}) {
  final clave = utf8.encode(mnemonic);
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

/// Nostr key for the phrase along the NIP-06 path
/// `m/44'/1237'/account'/0/0`. Returns the derived private
/// key as-is (hex, as in the spec's test vectors) and the
/// x-only public key. Note: NostrKeys.fromPrivateKey may
/// negate the private key to make y even; the public key
/// stays the same.
({String privateKey, String publicKey}) deriveNip06Key(String mnemonic,
    {int account = 0, String passphrase = ''}) {
  if (account < 0 || account >= 0x80000000) {
    throw ArgumentError('cuenta NIP-06 fuera de rango: $account');
  }
  mnemonicToEntropy(mnemonic); // validates words and checksum
  final maestra = Hmac(sha512, utf8.encode('Bitcoin seed'))
      .convert(bip39Seed(mnemonic, passphrase: passphrase))
      .bytes;
  var nodo = (
    privateKey: Uint8List.fromList(maestra.sublist(0, 32)),
    cadena: Uint8List.fromList(maestra.sublist(32)),
  );
  for (final indice in [44, 1237, account]) {
    nodo = _hijo(nodo, indice + 0x80000000);
  }
  nodo = _hijo(_hijo(nodo, 0), 0);
  final punto = multiplicar(aEntero(nodo.privateKey), generador)!;
  return (
    privateKey: bytesAHex(nodo.privateKey),
    publicKey: bytesAHex(aBytes(punto.$1)),
  );
}
