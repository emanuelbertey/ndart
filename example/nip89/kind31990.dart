// NIP-89, kind 31990: the application handler card.
//
// An app publishes a kind 31990 card so clients can
// discover which app opens an unknown kind: `d` is a
// random id, one `k` tag per kind it handles, and
// per-platform URL templates (`web`, `ios`, `android`)
// with the `<bech32>` placeholder the client replaces
// with the NIP-19 entity. `content` is optional
// kind-0-like metadata; empty means use the author's
// kind 0. Users recommend cards with kind 31989.
//
// This example builds a valid card and two rejected
// ones, checking each with the same validation the
// relay runs.
//
// Run it from the package root:
//
//   dart run example/nip89/kind31990.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/manejador_app.dart';

void main() {
  final app = ClavesNostr.generar();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // A card handling kinds 1 and 30023, with a web URL
  // template.
  final card = Evento.crear(app,
      kind: kindFichaApp,
      content: '{"name":"Example App"}',
      createdAt: now,
      tags: [
        ['d', 'example-app-1'],
        ['k', '1'],
        ['k', '30023'],
        ['web', 'https://example.com/e/<bech32>'],
      ]);
  print('handler card valid: ${motivoManejadorAppInvalido(card) == null}');

  // A card must declare at least one handled kind.
  final noKind = Evento.crear(app,
      kind: kindFichaApp,
      content: '',
      createdAt: now + 1,
      tags: [
        ['d', 'example-app-2'],
      ]);
  print('card without k rejected: ${motivoManejadorAppInvalido(noKind)}');

  // Kinds in `k` tags are canonical decimals, so the
  // `#k` filter matches the exact string clients ask for.
  final padded = Evento.crear(app,
      kind: kindFichaApp,
      content: '',
      createdAt: now + 2,
      tags: [
        ['d', 'example-app-3'],
        ['k', '01'],
      ]);
  print('padded kind rejected: ${motivoManejadorAppInvalido(padded)}');
}
