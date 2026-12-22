// NIP-19: official vectors from referencia/nips/19.md and round
// trip of every entity (npub/nsec/note/nprofile/nevent/
// naddr/nrelay), with rejections.
import 'package:ndart/bech32.dart';
import 'package:ndart/nip19.dart';
import 'package:test/test.dart';

void main() {
  const pub =
      '3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d';

  test('official spec vectors', () {
    expect(
      encodeNpub(pub),
      'npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6',
    );
    expect(
      decodeNip19(
        'npub10elfcs4fr0l0r8af98jlmgdh9c8tcxjvz9qkw038js35mp4dma8qzvjptg',
      ).special,
      '7e7e9c42a91bfef19fa929e5fda1b72e0ebc1a4c1141673e2794234d86addf4e',
    );
    expect(
      encodeNpub(
        '7e7e9c42a91bfef19fa929e5fda1b72e0ebc1a4c1141673e2794234d86addf4e',
      ),
      'npub10elfcs4fr0l0r8af98jlmgdh9c8tcxjvz9qkw038js35mp4dma8qzvjptg',
    );
    const nsec =
        'nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5';
    const private =
        '67dea2ed018072d675f5415ecfaed7d2597555e202d85b3d65ea4e58d2d92ffa';
    expect(decodeNip19(nsec).special, private);
    expect(encodeNsec(private), nsec);

    final profile = decodeNip19(
      'nprofile1qqsrhuxx8l9ex335q7he0f09aej04zpazpl0ne2cgukyawd24mayt8gpp4mhxue69uhhytnc9e3k7mgpz4mhxue69uhkg6nzv9ejuumpv34kytnrdaksjlyr9p',
    );
    expect(profile.type, 'nprofile');
    expect(profile.special, pub);
    expect(profile.relays, ['wss://r.x.com', 'wss://djbas.sadkb.com']);
    expect(
      encodeNprofile(pub, relays: ['wss://r.x.com', 'wss://djbas.sadkb.com']),
      'nprofile1qqsrhuxx8l9ex335q7he0f09aej04zpazpl0ne2cgukyawd24mayt8gpp4mhxue69uhhytnc9e3k7mgpz4mhxue69uhkg6nzv9ejuumpv34kytnrdaksjlyr9p',
    );
  });

  test('round trip: note, nevent, naddr, nrelay', () {
    final note = decodeNip19(encodeNote(pub));
    expect(note.type, 'note');
    expect(note.special, pub);

    final ev = decodeNip19(
      encodeNevent(
        pub,
        relays: ['wss://relay.example'],
        authorHex: pub,
        kind: 1,
      ),
    );
    expect(ev.type, 'nevent');
    expect(ev.special, pub);
    expect(ev.relays, ['wss://relay.example']);
    expect(ev.author, pub);
    expect(ev.kind, 1);

    final addr = decodeNip19(
      encodeNaddr('mi-articulo', pub, 30023, relays: ['wss://r.x.com']),
    );
    expect(addr.type, 'naddr');
    expect(addr.special, 'mi-articulo');
    expect(addr.author, pub);
    expect(addr.kind, 30023);
    // Empty d: normal replaceable event.
    expect(decodeNip19(encodeNaddr('', pub, 0)).special, '');

    final relay = decodeNip19(encodeNrelay('wss://r.x.com'));
    expect(relay.type, 'nrelay');
    expect(relay.special, 'wss://r.x.com');
  });

  test('unknown TLV is ignored, full uppercase is valid', () {
    final withExtra = bech32Encode('nprofile', [
      0, 32, ...List.filled(32, 7),
      99, 3, 1, 2, 3, // unknown type
    ]);
    expect(decodeNip19(withExtra).special, '07' * 32);
    expect(decodeNip19(encodeNpub(pub).toUpperCase()).special, pub);
  });

  test('rejections', () {
    // Tampered checksum.
    expect(() => decodeNip19('${encodeNpub(pub)}q'), throwsFormatException);
    // Mixed case.
    expect(
      () => decodeNip19(
        'Npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6',
      ),
      throwsFormatException,
    );
    // Unknown prefix and wrong length.
    expect(
      () => decodeNip19(bech32Encode('nfoo', List.filled(32, 1))),
      throwsFormatException,
    );
    expect(
      () => decodeNip19(bech32Encode('npub', List.filled(31, 1))),
      throwsFormatException,
    );
    // Truncated TLV and naddr without author/kind.
    expect(
      () => decodeNip19(bech32Encode('nevent', [0, 32, 1, 2])),
      throwsFormatException,
    );
    expect(
      () => decodeNip19(bech32Encode('naddr', [0, 1, 97])),
      throwsFormatException,
    );
    // Encoding with bad hex or out-of-range kind.
    expect(() => encodeNpub('xyz'), throwsFormatException);
    expect(() => encodeNaddr('d', pub, -1), throwsFormatException);
  });
}
