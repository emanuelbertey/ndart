// NIP-31, a custom kind with an `alt` summary.
//
// NIP-31 has no kind of its own: the `alt` tag rides on an
// event of a custom kind whose content does not read as
// text, so a client that only knows kind 1 can show the
// plain-text summary when the event appears referenced.
// Here the custom kind is 7777, a made-up chess move whose
// content is JSON.
//
// The tag is a SHOULD for the client creating the kind, not
// a relay requirement (the spec is even marked
// `unrecommended`), so the same event without `alt` is
// accepted too. The relay only validates the shape where
// the tag appears: at most one `alt`, exactly two elements,
// and a non-empty plain-text summary with no control
// characters other than newlines. Length is not capped.
//
// Run it from the package root:
//
//   dart run example/nip31/kind7777.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/resumen_alternativo.dart';

void main() {
  final ana = ClavesNostr.generar();

  // A custom kind with unreadable content: the `alt` tag is
  // the fallback a kind-1 client would display.
  final conAlt = Evento.crear(
    ana,
    kind: 7777,
    content: '{"move":"e4","board":"rnbqkbnr"}',
    tags: [
      ['alt', 'Chess game: Ana played e4'],
    ],
  );
  print('with alt: '
      '${motivoResumenAlternativoInvalido(conAlt) ?? 'ok'}');

  // Without `alt` it is accepted all the same: the relay
  // does not demand the summary.
  final sinAlt = Evento.crear(ana, kind: 7777, content: '{"move":"e5"}');
  print('without alt: '
      '${motivoResumenAlternativoInvalido(sinAlt) ?? 'ok'}');

  // Broken shapes the relay rejects without storing: two
  // summaries would be ambiguous, and an empty one says
  // nothing, so the tag should just be omitted.
  final duplicado = Evento.crear(
    ana,
    kind: 7777,
    content: '{}',
    tags: [
      ['alt', 'one summary'],
      ['alt', 'another summary'],
    ],
  );
  print('duplicate alt: ${motivoResumenAlternativoInvalido(duplicado)}');

  final vacio = Evento.crear(
    ana,
    kind: 7777,
    content: '{}',
    tags: [
      ['alt', '   '],
    ],
  );
  print('blank alt: ${motivoResumenAlternativoInvalido(vacio)}');
}
