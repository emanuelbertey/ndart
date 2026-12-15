// NIP-27, kind 1: `nostr:` references in note text.
//
// A mention is a NIP-21 URI inside the human-readable
// content: `nostr:` plus a NIP-19 entity (`npub`,
// `nprofile`, `note`, `nevent`, `naddr`, `nrelay`). Tags
// are optional and only decide notification: add a `p`
// tag so a mentioned profile is notified, or a `q` tag
// (NIP-18) so a quoted event counts as a quote. Without
// tags the mention still renders for readers.
//
// The relay requires none of this: an invalid mention is
// free text and the note is stored and relayed as is.
// These helpers are the client side: extract the valid
// references, build their notification tags, and swap
// each URI for something readable when displaying.
//
// Run it from the package root:
//
//   dart run example/nip27/kind1.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/nip21.dart';
import 'package:ndart/referencias_texto.dart';

void main() {
  final autora = ClavesNostr.generar();
  final mencionado = ClavesNostr.generar();
  final citada = Evento.crear(mencionado, kind: 1, content: 'hola');

  // The note text carries both references; the tags that
  // notify them come from the text itself, deduplicated.
  final texto = 'mirá ${uriNpub(mencionado.publica)}, '
      'citó esto: ${uriNote(citada.id)}';
  final nota = Evento.crear(
    autora,
    kind: 1,
    content: texto,
    tags: tagsParaReferencias(texto),
  );
  print('content: ${nota.content}');
  print('tags: ${nota.tags}');

  // Reading side: each valid reference knows its span in
  // the text and its decoded entity, so a client can
  // render a name or a preview in place of the URI.
  for (final ref in extraerReferencias(texto)) {
    print('${ref.entidad.tipo} at ${ref.inicio}..${ref.fin}');
  }
  print(reemplazarReferencias(texto, (ref) => '@${ref.entidad.tipo}'));

  // What does not validate stays free text: a bare NIP-19
  // code without the `nostr:` prefix, or a broken URI,
  // produces no reference and no tag.
  print('free text: '
      '${extraerReferencias('nostr:npub1ejemplo').length} references');
}
