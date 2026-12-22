// NIP-06: official vectors from referencia/nips/06.md, plus
// phrase validation (words, checksum, count), entropy<->phrase
// round trip and BIP39 list properties.
// Derivation is also crossed with banco/nip06.py, an
// independent Python implementation.
import 'package:ndart/nip06.dart';
import 'package:ndart/nip19.dart';
import 'package:ndart/bip39_words.dart';
import 'package:test/test.dart';

void main() {
  test('official 12-word vector', () {
    final key = deriveNip06Key(
      'leader monkey parrot ring guide accident before fence '
      'cannon height naive bean',
    );
    expect(
      key.privateKey,
      '7f7ff03d123792d6ac594bfa67bf6d0c0ab55b6b1fdb6249303fe861f1ccba9a',
    );
    expect(
      key.publicKey,
      '17162c921dc4d2518f9a101db33695df1afb56ab82f5ff3e5da6eec3ca5cd917',
    );
    expect(
      encodeNsec(key.privateKey),
      'nsec10allq0gjx7fddtzef0ax00mdps9t2kmtrldkyjfs8l5xruwvh2dq0lhhkp',
    );
    expect(
      encodeNpub(key.publicKey),
      'npub1zutzeysacnf9rru6zqwmxd54mud0k44tst6l70ja5mhv8jjumytsd2x7nu',
    );
  });

  test('official 24-word vector', () {
    final key = deriveNip06Key(
      'what bleak badge arrange retreat wolf trade produce cricket '
      'blur garlic valid proud rude strong choose busy staff weather '
      'area salt hollow arm fade',
    );
    expect(
      key.privateKey,
      'c15d739894c81a2fcfd3a2df85a0d2c0dbc47a280d092799f144d73d7ae78add',
    );
    expect(
      key.publicKey,
      'd41b22899549e1f3d335a31002cfd382174006e166d3e658e3a5eecdb6463573',
    );
    expect(
      encodeNsec(key.privateKey),
      'nsec1c9wh8xy5eqdzln7n5t0ctgxjcrdug73gp5yj0x03gntn67h83twssdfhel',
    );
    expect(
      encodeNpub(key.publicKey),
      'npub16sdj9zv4f8sl85e45vgq9n7nsgt5qphpvmf7vk8r5hhvmdjxx4es8rq74h',
    );
  });

  test('account and passphrase change the key, and it is deterministic', () {
    const phrase =
        'leader monkey parrot ring guide accident before '
        'fence cannon height naive bean';
    final base = deriveNip06Key(phrase);
    expect(deriveNip06Key(phrase), base);
    expect(
      deriveNip06Key(phrase, account: 1).privateKey,
      isNot(base.privateKey),
    );
    expect(
      deriveNip06Key(phrase, passphrase: 'TREZOR').privateKey,
      isNot(base.privateKey),
    );
    expect(() => deriveNip06Key(phrase, account: -1), throwsArgumentError);
  });

  test('invalid phrase is rejected before deriving', () {
    // Tampered checksum: last word swapped for another from the list.
    expect(
      () => deriveNip06Key(
        'leader monkey parrot ring guide '
        'accident before fence cannon height naive zoo',
      ),
      throwsFormatException,
    );
    // Word outside the list.
    expect(
      () => deriveNip06Key(
        'leader monkey parrot ring guide '
        'accident before fence cannon height naive nostr',
      ),
      throwsFormatException,
    );
    // Count that is not 12/15/18/21/24.
    expect(
      () => mnemonicToEntropy('abandon ability able'),
      throwsFormatException,
    );
    expect(() => mnemonicToEntropy(''), throwsFormatException);
  });

  test('entropy <-> phrase round trip', () {
    // Known BIP39 vector: 16 zero bytes.
    expect(
      entropyToMnemonic(List.filled(16, 0)),
      '${List.filled(11, 'abandon').join(' ')} about',
    );
    for (final length in [16, 20, 24, 28, 32]) {
      final entropy = List.generate(length, (i) => (i * 37 + length) & 0xff);
      expect(mnemonicToEntropy(entropyToMnemonic(entropy)), entropy);
    }
    expect(() => entropyToMnemonic(List.filled(15, 0)), throwsArgumentError);
  });

  test('BIP39 list: 2048, sorted, unique 4-prefix', () {
    final words = bip39WordsText.split(' ');
    expect(words, hasLength(2048));
    expect(words.first, 'abandon');
    expect(words.last, 'zoo');
    expect(words.toSet(), hasLength(2048));
    expect(
      words.map((p) => p.length <= 4 ? p : p.substring(0, 4)).toSet(),
      hasLength(2048),
    );
    final ordered = [...words]..sort();
    expect(words, ordered);
  });
}
