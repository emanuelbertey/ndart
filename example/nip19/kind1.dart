// NIP-19, kind 1: referencing a note and its author in
// bech32.
//
// NIP-19 defines no event kind of its own; it defines the
// bech32 (BIP-173) string forms clients show and share:
// "npub" for a public key, "nsec" for a private key and
// "note" for the id of an event, typically a kind 1 note.
// Each is the prefix, the separator "1", the 32 payload
// bytes regrouped to 5-bit values, and a six-character
// checksum, so a mistyped character is caught instead of
// silently pointing at another key or event. The TLV
// entities (nprofile, nevent, naddr, nrelay) add relay
// hints and metadata on the same base; see nip19.dart.
//
// This example builds a kind 1 note, encodes its id as a
// "note" and the author's key as an "npub" with the
// low-level bech32 functions, decodes both back, and shows
// a corrupted checksum rejected.
//
// Run it from the package root:
//
//   dart run example/nip19/kind1.dart

import 'package:ndart/bech32.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/hex.dart';

void main() {
  final ana = ClavesNostr.generar();
  final note = Evento.crear(
    ana,
    kind: 1,
    content: 'hello, bech32',
    tags: [],
  );

  // The payload is the raw 32 bytes; hex is only the
  // in-memory form ndart keeps ids and keys in.
  final noteRef = bech32Codificar('note', hexABytes(note.id));
  final npub = bech32Codificar('npub', hexABytes(ana.publica));
  print('note: $noteRef');
  print('npub: $npub');

  // Decoding returns the prefix and the payload bytes; the
  // caller checks the prefix is the entity it expected.
  final (noteHrp, noteBytes) = bech32Decodificar(noteRef);
  print('decoded note prefix: $noteHrp');
  print('decoded note id matches: ${bytesAHex(noteBytes) == note.id}');
  final (npubHrp, npubBytes) = bech32Decodificar(npub);
  print('decoded npub prefix: $npubHrp');
  print('decoded npub key matches: ${bytesAHex(npubBytes) == ana.publica}');

  // One changed character breaks the checksum, so the
  // string is rejected instead of resolving to a wrong id.
  final corrupted = '${noteRef.substring(0, noteRef.length - 1)}'
      '${noteRef.endsWith('q') ? 'p' : 'q'}';
  try {
    bech32Decodificar(corrupted);
    print('corrupted accepted: true');
  } on FormatException catch (e) {
    print('corrupted rejected: ${e.message}');
  }
}
