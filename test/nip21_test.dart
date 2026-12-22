// NIP-21: `nostr:` URI over NIP-19 entities. Spec
// examples (referencia/nips/21.md), round trip of each allowed
// entity and rejections: `nsec` never, `nostr://`, path/query/
// fragment, tampered checksum and foreign scheme. It is a client
// library like NIP-19: the relay does not require it in content.
import 'package:ndart/nip19.dart';
import 'package:ndart/nip21.dart';
import 'package:test/test.dart';

void main() {
  const pub =
      '3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d';

  test('spec examples', () {
    final npub = decodeNostrUri(
      'nostr:npub1sn0wdenkukak0d9dfczzeacvhkrgz92ak56egt7vdgzn8pv2wfqqhrjdv9',
    );
    expect(npub.type, 'npub');
    expect(npub.special.length, 64);

    final profile = decodeNostrUri(
      'nostr:nprofile1qqsrhuxx8l9ex335q7he0f09aej04zpazpl0ne2cgukyawd24mayt8gpp4mhxue69uhhytnc9e3k7mgpz4mhxue69uhkg6nzv9ejuumpv34kytnrdaksjlyr9p',
    );
    expect(profile.type, 'nprofile');
    expect(profile.special, pub);
    expect(profile.relays, ['wss://r.x.com', 'wss://djbas.sadkb.com']);

    final event = decodeNostrUri(
      'nostr:nevent1qqstna2yrezu5wghjvswqqculvvwxsrcvu7uc0f78gan4xqhvz49d9spr3mhxue69uhkummnw3ez6un9d3shjtn4de6x2argwghx6egpr4mhxue69uhkummnw3ez6ur4vgh8wetvd3hhyer9wghxuet5nxnepm',
    );
    expect(event.type, 'nevent');
    expect(event.special.length, 64);
    expect(event.relays, isNotEmpty);

    // rel="alternate" and rel="me" from the spec.
    final addr = decodeNostrUri(
      'nostr:naddr1qqyrzwrxvc6ngvfkqyghwumn8ghj7enfv96x5ctx9e3k7mgzyqalp33lewf5vdq847t6te0wvnags0gs0mu72kz8938tn24wlfze6qcyqqq823cph95ag',
    );
    expect(addr.type, 'naddr');
    expect(addr.kind, 30023);
    final me = decodeNostrUri(
      'nostr:nprofile1qyxhwumn8ghj7mn0wvhxcmmvqyd8wumn8ghj7un9d3shjtnhv4ehgetjde38gcewvdhk6qpq80cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwswpnfsn',
    );
    expect(me.type, 'nprofile');
    expect(me.special, pub);
  });

  test('round trip of each allowed entity', () {
    expect(
      uriNpub(pub),
      'nostr:npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6',
    );
    expect(decodeNostrUri(uriNpub(pub)).special, pub);
    expect(decodeNostrUri(uriNote(pub)).type, 'note');
    expect(decodeNostrUri(uriNprofile(pub, relays: ['wss://r.x.com'])).relays, [
      'wss://r.x.com',
    ]);
    final ev = decodeNostrUri(
      uriNevent(pub, relays: ['wss://r.x.com'], authorHex: pub, kind: 1),
    );
    expect(ev.author, pub);
    expect(ev.kind, 1);
    final addr = decodeNostrUri(uriNaddr('mi-articulo', pub, 30023));
    expect(addr.special, 'mi-articulo');
    expect(addr.kind, 30023);
    // nrelay deprecated in NIP-19 but defined: the NIP-21 spec
    // only excludes nsec.
    expect(
      decodeNostrUri(uriNostr(encodeNrelay('wss://r.x.com'))).special,
      'wss://r.x.com',
    );
    // Uppercase: RFC 3986 scheme and full bech32; when building it
    // normalizes to lowercase.
    expect(
      decodeNostrUri('NOSTR:${encodeNpub(pub).toUpperCase()}').special,
      pub,
    );
    expect(uriNostr(encodeNpub(pub).toUpperCase()), uriNpub(pub));
    expect(isNostrUri(uriNpub(pub)), isTrue);
  });

  test('rejections', () {
    const nsec =
        'nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5';
    // The spec exclusion: private key never in a URI,
    // neither building nor parsing it.
    expect(() => uriNostr(nsec), throwsFormatException);
    expect(() => decodeNostrUri('nostr:$nsec'), throwsFormatException);
    expect(isNostrUri('nostr:$nsec'), isFalse);

    final good = uriNpub(pub);
    for (final badOne in [
      '',
      'nostr:',
      'nostr://npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6',
      '$good/extra',
      '$good?x=1',
      '$good#frag',
      ' $good',
      '$good ',
      'https://example.com/$good',
      'nostr:npub1ejemplo', // invalid checksum/shape
      '${good}q', // tampered checksum
      encodeNpub(pub), // without scheme it is not a NIP-21 URI
      'nostr:${pub}', // bare hex is not a NIP-19 entity
    ]) {
      expect(
        () => decodeNostrUri(badOne),
        throwsFormatException,
        reason: badOne,
      );
      expect(isNostrUri(badOne), isFalse, reason: badOne);
    }
    expect(() => uriNostr('npub1ejemplo'), throwsFormatException);
    expect(() => uriNpub('no-es-hex'), throwsFormatException);
  });
}
