/// NIP-21: URI `nostr:` sobre entidades NIP-19. Ejemplos de la
/// spec (referencia/nips/21.md), ida y vuelta de cada entidad
/// permitida y rechazos: `nsec` nunca, `nostr://`, ruta/query/
/// fragmento, checksum tocado y esquema ajeno. Es librería de
/// cliente como NIP-19: el relay no la exige en el content.
import 'package:ndart/nip19.dart';
import 'package:ndart/nip21.dart';
import 'package:test/test.dart';

void main() {
  const pub =
      '3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d';

  test('ejemplos de la spec', () {
    final npub = decodificarUriNostr(
        'nostr:npub1sn0wdenkukak0d9dfczzeacvhkrgz92ak56egt7vdgzn8pv2wfqqhrjdv9');
    expect(npub.tipo, 'npub');
    expect(npub.especial.length, 64);

    final perfil = decodificarUriNostr(
        'nostr:nprofile1qqsrhuxx8l9ex335q7he0f09aej04zpazpl0ne2cgukyawd24mayt8gpp4mhxue69uhhytnc9e3k7mgpz4mhxue69uhkg6nzv9ejuumpv34kytnrdaksjlyr9p');
    expect(perfil.tipo, 'nprofile');
    expect(perfil.especial, pub);
    expect(perfil.relays, ['wss://r.x.com', 'wss://djbas.sadkb.com']);

    final evento = decodificarUriNostr(
        'nostr:nevent1qqstna2yrezu5wghjvswqqculvvwxsrcvu7uc0f78gan4xqhvz49d9spr3mhxue69uhkummnw3ez6un9d3shjtn4de6x2argwghx6egpr4mhxue69uhkummnw3ez6ur4vgh8wetvd3hhyer9wghxuet5nxnepm');
    expect(evento.tipo, 'nevent');
    expect(evento.especial.length, 64);
    expect(evento.relays, isNotEmpty);

    // rel="alternate" y rel="me" de la spec.
    final addr = decodificarUriNostr(
        'nostr:naddr1qqyrzwrxvc6ngvfkqyghwumn8ghj7enfv96x5ctx9e3k7mgzyqalp33lewf5vdq847t6te0wvnags0gs0mu72kz8938tn24wlfze6qcyqqq823cph95ag');
    expect(addr.tipo, 'naddr');
    expect(addr.kind, 30023);
    final me = decodificarUriNostr(
        'nostr:nprofile1qyxhwumn8ghj7mn0wvhxcmmvqyd8wumn8ghj7un9d3shjtnhv4ehgetjde38gcewvdhk6qpq80cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwswpnfsn');
    expect(me.tipo, 'nprofile');
    expect(me.especial, pub);
  });

  test('ida y vuelta de cada entidad permitida', () {
    expect(uriNpub(pub),
        'nostr:npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6');
    expect(decodificarUriNostr(uriNpub(pub)).especial, pub);
    expect(decodificarUriNostr(uriNote(pub)).tipo, 'note');
    expect(
        decodificarUriNostr(uriNprofile(pub, relays: ['wss://r.x.com'])).relays,
        ['wss://r.x.com']);
    final ev = decodificarUriNostr(
        uriNevent(pub, relays: ['wss://r.x.com'], autorHex: pub, kind: 1));
    expect(ev.autor, pub);
    expect(ev.kind, 1);
    final addr = decodificarUriNostr(uriNaddr('mi-articulo', pub, 30023));
    expect(addr.especial, 'mi-articulo');
    expect(addr.kind, 30023);
    // nrelay deprecado en NIP-19 pero definido: la spec de NIP-21
    // solo excluye nsec.
    expect(
        decodificarUriNostr(uriNostr(codificarNrelay('wss://r.x.com')))
            .especial,
        'wss://r.x.com');
    // Mayúsculas: esquema RFC 3986 y bech32 total; al armar se
    // normaliza a minúsculas.
    expect(
        decodificarUriNostr('NOSTR:${codificarNpub(pub).toUpperCase()}')
            .especial,
        pub);
    expect(uriNostr(codificarNpub(pub).toUpperCase()), uriNpub(pub));
    expect(esUriNostr(uriNpub(pub)), isTrue);
  });

  test('rechazos', () {
    const nsec =
        'nsec1vl029mgpspedva04g90vltkh6fvh240zqtv9k0t9af8935ke9laqsnlfe5';
    // La exclusión de la spec: clave privada nunca en una URI,
    // ni armándola ni parseándola.
    expect(() => uriNostr(nsec), throwsFormatException);
    expect(() => decodificarUriNostr('nostr:$nsec'), throwsFormatException);
    expect(esUriNostr('nostr:$nsec'), isFalse);

    final buena = uriNpub(pub);
    for (final mala in [
      '',
      'nostr:',
      'nostr://npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6',
      '$buena/extra',
      '$buena?x=1',
      '$buena#frag',
      ' $buena',
      '$buena ',
      'https://example.com/$buena',
      'nostr:npub1ejemplo', // checksum/forma inválidos
      '${buena}q', // checksum tocado
      codificarNpub(pub), // sin esquema no es URI NIP-21
      'nostr:${pub}', // hex pelado no es entidad NIP-19
    ]) {
      expect(() => decodificarUriNostr(mala), throwsFormatException,
          reason: mala);
      expect(esUriNostr(mala), isFalse, reason: mala);
    }
    expect(() => uriNostr('npub1ejemplo'), throwsFormatException);
    expect(() => uriNpub('no-es-hex'), throwsFormatException);
  });
}
