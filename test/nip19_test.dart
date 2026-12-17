/// NIP-19: vectores oficiales de referencia/nips/19.md e ida y
/// vuelta de todas las entidades (npub/nsec/note/nprofile/nevent/
/// naddr/nrelay), con rechazos.
import 'package:ndart/bech32.dart';
import 'package:ndart/nip19.dart';
import 'package:test/test.dart';

void main() {
  const pub =
      '3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d';

  test('vectores oficiales de la spec', () {
    expect(encodeNpub(pub),
        'npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6');
    expect(
        decodeNip19(
                'npub10elfcs4fr0l0r8af98jlmgdh9c8tcxjvz9qkw038js35mp4dma8qzvjptg')
            .especial,
        '7e7e9c42a91bfef19fa929e5fda1b72e0ebc1a4c1141673e2794234d86addf4e');
    expect(
        encodeNpub(
            '7e7e9c42a91bfef19fa929e5fda1b72e0ebc1a4c1141673e2794234d86addf4e'),
        'npub10elfcs4fr0l0r8af98jlmgdh9c8tcxjvz9qkw038js35mp4dma8qzvjptg');
    const nsec =
        'nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5';
    const privada =
        '67dea2ed018072d675f5415ecfaed7d2597555e202d85b3d65ea4e58d2d92ffa';
    expect(decodeNip19(nsec).especial, privada);
    expect(encodeNsec(privada), nsec);

    final perfil = decodeNip19(
        'nprofile1qqsrhuxx8l9ex335q7he0f09aej04zpazpl0ne2cgukyawd24mayt8gpp4mhxue69uhhytnc9e3k7mgpz4mhxue69uhkg6nzv9ejuumpv34kytnrdaksjlyr9p');
    expect(perfil.tipo, 'nprofile');
    expect(perfil.especial, pub);
    expect(perfil.relays, ['wss://r.x.com', 'wss://djbas.sadkb.com']);
    expect(
        encodeNprofile(pub,
            relays: ['wss://r.x.com', 'wss://djbas.sadkb.com']),
        'nprofile1qqsrhuxx8l9ex335q7he0f09aej04zpazpl0ne2cgukyawd24mayt8gpp4mhxue69uhhytnc9e3k7mgpz4mhxue69uhkg6nzv9ejuumpv34kytnrdaksjlyr9p');
  });

  test('ida y vuelta: note, nevent, naddr, nrelay', () {
    final note = decodeNip19(encodeNote(pub));
    expect(note.tipo, 'note');
    expect(note.especial, pub);

    final ev = decodeNip19(encodeNevent(pub,
        relays: ['wss://relay.example'], authorHex: pub, kind: 1));
    expect(ev.tipo, 'nevent');
    expect(ev.especial, pub);
    expect(ev.relays, ['wss://relay.example']);
    expect(ev.autor, pub);
    expect(ev.kind, 1);

    final addr = decodeNip19(
        encodeNaddr('mi-articulo', pub, 30023, relays: ['wss://r.x.com']));
    expect(addr.tipo, 'naddr');
    expect(addr.especial, 'mi-articulo');
    expect(addr.autor, pub);
    expect(addr.kind, 30023);
    // d vacío: evento reemplazable normal.
    expect(decodeNip19(encodeNaddr('', pub, 0)).especial, '');

    final relay = decodeNip19(encodeNrelay('wss://r.x.com'));
    expect(relay.tipo, 'nrelay');
    expect(relay.especial, 'wss://r.x.com');
  });

  test('TLV desconocido se ignora, mayúsculas totales valen', () {
    final conExtra = bech32Encode('nprofile', [
      0, 32, ...List.filled(32, 7),
      99, 3, 1, 2, 3, // tipo desconocido
    ]);
    expect(decodeNip19(conExtra).especial, '07' * 32);
    expect(decodeNip19(encodeNpub(pub).toUpperCase()).especial, pub);
  });

  test('rechazos', () {
    // Checksum tocado.
    expect(() => decodeNip19('${encodeNpub(pub)}q'),
        throwsFormatException);
    // Mezcla de mayúsculas.
    expect(
        () => decodeNip19(
            'Npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6'),
        throwsFormatException);
    // Prefijo desconocido y largo equivocado.
    expect(() => decodeNip19(bech32Encode('nfoo', List.filled(32, 1))),
        throwsFormatException);
    expect(() => decodeNip19(bech32Encode('npub', List.filled(31, 1))),
        throwsFormatException);
    // TLV truncado y naddr sin author/kind.
    expect(() => decodeNip19(bech32Encode('nevent', [0, 32, 1, 2])),
        throwsFormatException);
    expect(
        () => decodeNip19(bech32Encode('naddr', [0, 1, 97])),
        throwsFormatException);
    // Codificar con hex malo o kind fuera de rango.
    expect(() => encodeNpub('xyz'), throwsFormatException);
    expect(() => encodeNaddr('d', pub, -1), throwsFormatException);
  });
}
