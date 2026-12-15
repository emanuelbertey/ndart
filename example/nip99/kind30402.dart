// NIP-99, kind 30402: a classified listing.
//
// A kind 30402 event is an addressable listing: the Markdown
// description goes in `content`, the editable identity in the
// `d` tag, so a newer version with the same author, kind, and
// `d` replaces the old one (for example when it is sold).
// Kind 30403 is the same shape for a draft or inactive
// listing, which may be incomplete.
//
// This example builds a complete listing and an incomplete
// draft, then checks both with the same shape validation the
// relay runs, plus a malformed listing it rejects.
//
// Run it from the package root:
//
//   dart run example/nip99/kind30402.dart

import 'package:ndart/clasificado.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';

void main() {
  final ana = ClavesNostr.generar();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // A complete published listing.
  final listing = Evento.crear(ana,
      kind: kindClasificado,
      content: 'Selling a **bicycle**, barely used.',
      createdAt: now,
      tags: [
        ['d', 'bicycle-29'],
        ['title', 'Bicycle, 29 inch wheels'],
        ['summary', 'Barely used, recently serviced'],
        ['published_at', '${now - 3600}'],
        ['t', 'bicycles'],
        ['image', 'https://example.com/bike.jpg', '256x256'],
        ['location', 'Montevideo'],
        ['price', '100', 'USD'],
        ['status', 'active'],
        ['g', '6gydj'],
      ]);
  print('listing kind ${listing.kind}: ${listing.content}');
  print('valid: ${motivoClasificadoInvalido(listing) == null}');

  // A draft may be incomplete: no title or description yet.
  final draft =
      Evento.crear(ana, kind: kindBorradorClasificado, content: '', tags: [
    ['d', 'next-listing'],
  ]);
  print('draft valid: ${motivoClasificadoInvalido(draft) == null}');

  // A published listing without a title is rejected.
  final noTitle = Evento.crear(ana,
      kind: kindClasificado,
      content: 'No title here.',
      tags: [
        ['d', 'untitled'],
      ]);
  print('no title rejected: ${motivoClasificadoInvalido(noTitle)}');
}
