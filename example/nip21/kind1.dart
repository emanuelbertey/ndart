// NIP-21, kind 1: linking a profile from a note with a
// "nostr:" URI.
//
// A kind 1 note mentions another user by putting a NIP-19
// entity behind the "nostr:" scheme in the content, for
// example "nostr:nprofile1...". The relay stores that text
// as-is; the reading client parses the URI to resolve who
// was mentioned. A private key ("nsec") never goes in a URI.
//
// Run it from the package root:
//
//   dart run example/nip21/kind1.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/nip21.dart';

void main() {
  final ana = ClavesNostr.generar();
  final beto = ClavesNostr.generar();

  // Build the shareable URI for Beto's profile, with a relay
  // hint so other clients know where to fetch his kind 0.
  final mention = uriNprofile(
    beto.publica,
    relays: ['wss://relay.ejemplo.com'],
  );
  print('mention URI: $mention');

  // The note itself is an ordinary kind 1 event; the URI is
  // just part of the text, plus the usual "p" tag.
  final note = Evento.crear(
    ana,
    kind: 1,
    content: 'hola $mention',
    tags: [
      ['p', beto.publica],
    ],
  );
  print('kind 1 content: ${note.content}');
  print('kind 1 valid: ${note.validar() == null}');

  // A reading client parses the URI back to the entity.
  final decoded = decodificarUriNostr(mention);
  print('URI type: ${decoded.tipo}');
  print('URI key matches: ${decoded.especial == beto.publica}');
  print('URI relays: ${decoded.relays}');
  print('is a nostr URI: ${esUriNostr(mention)}');
  print('plain text is not: ${esUriNostr('hola')}');
}
