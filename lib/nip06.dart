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

import 'curve.dart';
import 'hex.dart';
import 'bip39_words.dart';

final _words = bip39WordsText.split(' ');
final _wordIndex = {for (var i = 0; i < _words.length; i++) _words[i]: i};

/// Entropy of a valid phrase: 12/15/18/21/24 words from the
/// English list, with the correct BIP39 checksum (the
/// first ENT/32 bits of SHA256(entropy)). A phrase with
/// extra spaces or a word outside the list throws a
/// [FormatException].
Uint8List mnemonicToEntropy(String mnemonic) {
  final words = mnemonic.split(' ');
  if (!const {12, 15, 18, 21, 24}.contains(words.length)) {
    throw FormatException(
      'frase mnemónica: 12/15/18/21/24 palabras, van ${words.length}',
    );
  }
  var bits = BigInt.zero;
  for (final word in words) {
    final i = _wordIndex[word];
    if (i == null) {
      throw FormatException('palabra fuera de la lista BIP39: $word');
    }
    bits = (bits << 11) | BigInt.from(i);
  }
  final bitsChecksum = words.length * 11 ~/ 33;
  final entropyBits = words.length * 11 - bitsChecksum;
  final entropy = toBytes(bits >> bitsChecksum, entropyBits ~/ 8);
  final expected = sha256.convert(entropy).bytes[0] >> (8 - bitsChecksum);
  if ((bits & BigInt.from((1 << bitsChecksum) - 1)).toInt() != expected) {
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
  var bits = (toInt(entropy) << bitsChecksum) | BigInt.from(checksum);
  final total = (entropy.length * 8 + bitsChecksum) ~/ 11;
  final mask = BigInt.from(0x7ff);
  final words = List<String>.filled(total, '');
  for (var i = total - 1; i >= 0; i--) {
    words[i] = _words[(bits & mask).toInt()];
    bits >>= 11;
  }
  return words.join(' ');
}

/// 64-byte BIP39 seed: PBKDF2-HMAC-SHA512, 2048 rounds,
/// salt `mnemonic` + passphrase. It does not validate the
/// phrase: to derive a key use [deriveNip06Key], which
/// validates words and checksum first.
Uint8List bip39Seed(String mnemonic, {String passphrase = ''}) {
  final key = utf8.encode(mnemonic);
  var u = Hmac(
    sha512,
    key,
  ).convert([...utf8.encode('mnemonic$passphrase'), 0, 0, 0, 1]).bytes;
  final output = Uint8List.fromList(u);
  for (var round = 1; round < 2048; round++) {
    u = Hmac(sha512, key).convert(u).bytes;
    for (var i = 0; i < 64; i++) {
      output[i] ^= u[i];
    }
  }
  return output;
}

/// A BIP32 node: 32-byte private key and chain code.
typedef _Node = ({Uint8List privateKey, Uint8List chainCode});

_Node _child(_Node parent, int index) {
  final data = index >= 0x80000000
      ? [0, ...parent.privateKey, ...toBytes(BigInt.from(index), 4)]
      : [
          ..._compressedPublicKey(parent.privateKey),
          ...toBytes(BigInt.from(index), 4),
        ];
  final i = Hmac(sha512, parent.chainCode).convert(data).bytes;
  final childKey = (toInt(i.sublist(0, 32)) + toInt(parent.privateKey)) % n;
  if (childKey == BigInt.zero || toInt(i.sublist(0, 32)) >= n) {
    // BIP32 asks to retry with the next index; with a fixed
    // path that would silently change the key, so it aborts
    // instead: probability ~2^-128, never happens in
    // practice.
    throw StateError('derivación BIP32 inválida en índice $index');
  }
  return (
    privateKey: toBytes(childKey),
    chainCode: Uint8List.fromList(i.sublist(32)),
  );
}

Uint8List _compressedPublicKey(Uint8List privateKey) {
  final point = multiply(toInt(privateKey), generator)!;
  return Uint8List.fromList([
    point.$2.isOdd ? 0x03 : 0x02,
    ...toBytes(point.$1),
  ]);
}

/// Nostr key for the phrase along the NIP-06 path
/// `m/44'/1237'/account'/0/0`. Returns the derived private
/// key as-is (hex, as in the spec's test vectors) and the
/// x-only public key. Note: NostrKeys.fromPrivateKey may
/// negate the private key to make y even; the public key
/// stays the same.
({String privateKey, String publicKey}) deriveNip06Key(
  String mnemonic, {
  int account = 0,
  String passphrase = '',
}) {
  if (account < 0 || account >= 0x80000000) {
    throw ArgumentError('cuenta NIP-06 fuera de rango: $account');
  }
  mnemonicToEntropy(mnemonic); // validates words and checksum
  final master = Hmac(
    sha512,
    utf8.encode('Bitcoin seed'),
  ).convert(bip39Seed(mnemonic, passphrase: passphrase)).bytes;
  var node = (
    privateKey: Uint8List.fromList(master.sublist(0, 32)),
    chainCode: Uint8List.fromList(master.sublist(32)),
  );
  for (final index in [44, 1237, account]) {
    node = _child(node, index + 0x80000000);
  }
  node = _child(_child(node, 0), 0);
  final point = multiply(toInt(node.privateKey), generator)!;
  return (
    privateKey: bytesToHex(node.privateKey),
    publicKey: bytesToHex(toBytes(point.$1)),
  );
}
