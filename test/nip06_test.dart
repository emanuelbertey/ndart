/// NIP-06: vectores oficiales de referencia/nips/06.md, más
/// validación de frase (palabras, checksum, cantidad), ida y
/// vuelta entropía<->frase y propiedades de la lista BIP39.
/// La derivación se cruza además con banco/nip06.py, una
/// implementación Python independiente.
import 'package:ndart/nip06.dart';
import 'package:ndart/nip19.dart';
import 'package:ndart/bip39_words.dart';
import 'package:test/test.dart';

void main() {
  test('vector oficial 12 palabras', () {
    final clave =
        deriveNip06Key('leader monkey parrot ring guide accident before fence '
            'cannon height naive bean');
    expect(clave.privateKey,
        '7f7ff03d123792d6ac594bfa67bf6d0c0ab55b6b1fdb6249303fe861f1ccba9a');
    expect(clave.publicKey,
        '17162c921dc4d2518f9a101db33695df1afb56ab82f5ff3e5da6eec3ca5cd917');
    expect(encodeNsec(clave.privateKey),
        'nsec10allq0gjx7fddtzef0ax00mdps9t2kmtrldkyjfs8l5xruwvh2dq0lhhkp');
    expect(encodeNpub(clave.publicKey),
        'npub1zutzeysacnf9rru6zqwmxd54mud0k44tst6l70ja5mhv8jjumytsd2x7nu');
  });

  test('vector oficial 24 palabras', () {
    final clave = deriveNip06Key(
        'what bleak badge arrange retreat wolf trade produce cricket '
        'blur garlic valid proud rude strong choose busy staff weather '
        'area salt hollow arm fade');
    expect(clave.privateKey,
        'c15d739894c81a2fcfd3a2df85a0d2c0dbc47a280d092799f144d73d7ae78add');
    expect(clave.publicKey,
        'd41b22899549e1f3d335a31002cfd382174006e166d3e658e3a5eecdb6463573');
    expect(encodeNsec(clave.privateKey),
        'nsec1c9wh8xy5eqdzln7n5t0ctgxjcrdug73gp5yj0x03gntn67h83twssdfhel');
    expect(encodeNpub(clave.publicKey),
        'npub16sdj9zv4f8sl85e45vgq9n7nsgt5qphpvmf7vk8r5hhvmdjxx4es8rq74h');
  });

  test('cuenta y passphrase cambian la clave, y es determinista', () {
    const frase = 'leader monkey parrot ring guide accident before '
        'fence cannon height naive bean';
    final base = deriveNip06Key(frase);
    expect(deriveNip06Key(frase), base);
    expect(
        deriveNip06Key(frase, account: 1).privateKey, isNot(base.privateKey));
    expect(deriveNip06Key(frase, passphrase: 'TREZOR').privateKey,
        isNot(base.privateKey));
    expect(() => deriveNip06Key(frase, account: -1), throwsArgumentError);
  });

  test('frase inválida se rechaza antes de derivar', () {
    // Checksum tocado: última palabra cambiada por otra de lista.
    expect(
        () => deriveNip06Key('leader monkey parrot ring guide '
            'accident before fence cannon height naive zoo'),
        throwsFormatException);
    // Palabra fuera de lista.
    expect(
        () => deriveNip06Key('leader monkey parrot ring guide '
            'accident before fence cannon height naive nostr'),
        throwsFormatException);
    // Cantidad que no es 12/15/18/21/24.
    expect(
        () => mnemonicToEntropy('abandon ability able'), throwsFormatException);
    expect(() => mnemonicToEntropy(''), throwsFormatException);
  });

  test('ida y vuelta entropía <-> frase', () {
    // Vector BIP39 conocido: 16 bytes en cero.
    expect(entropyToMnemonic(List.filled(16, 0)),
        '${List.filled(11, 'abandon').join(' ')} about');
    for (final largo in [16, 20, 24, 28, 32]) {
      final entropia = List.generate(largo, (i) => (i * 37 + largo) & 0xff);
      expect(mnemonicToEntropy(entropyToMnemonic(entropia)), entropia);
    }
    expect(() => entropyToMnemonic(List.filled(15, 0)), throwsArgumentError);
  });

  test('lista BIP39: 2048, ordenada, prefijo de 4 único', () {
    final palabras = bip39WordsText.split(' ');
    expect(palabras, hasLength(2048));
    expect(palabras.first, 'abandon');
    expect(palabras.last, 'zoo');
    expect(palabras.toSet(), hasLength(2048));
    expect(palabras.map((p) => p.length <= 4 ? p : p.substring(0, 4)).toSet(),
        hasLength(2048));
    final ordenadas = [...palabras]..sort();
    expect(palabras, ordenadas);
  });
}
