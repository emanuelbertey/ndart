// NIP-08, kind 1: legacy mentions.
//
// Old notes mention a pubkey or an event with `#[index]` in the
// content, where index is the 0-based position of the `p` or
// `e` tag in the tag array. It is deprecated in favor of
// NIP-27, but readers still have to handle it: a valid mention
// can be replaced with a name or link, while an invalid index
// (out of range, or pointing at another tag) stays plain text.
// The relay just stores and forwards the note as usual.
//
// Run it from the package root:
//
//   dart run example/nip08/kind1.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/menciones_legadas.dart';

void main() {
  final ana = ClavesNostr.generar();
  final beto = ClavesNostr.generar();

  // Creator side: mentioning Beto appends his `p` tag and
  // gives back the `#[0]` text to embed in the content.
  final mencion = mencionarLegado([], 'p', beto.publica);
  final nota = Evento.crear(
    ana,
    kind: 1,
    content: 'hola ${mencion.texto}, y esto #[9] no es mencion',
    tags: mencion.tags,
  );
  print('kind: ${nota.kind}, content: ${nota.content}');
  print('tags: ${nota.tags}, valid: ${nota.validar() == null}');

  // Reader side: replace the valid mention with a display
  // name; the out-of-range `#[9]` is left as plain text.
  final leido = reemplazarMencionesLegadas(
    nota.content,
    nota.tags,
    (m) => '@beto (${m.tipo}:${m.valor.substring(0, 8)}...)',
  );
  print('read as: $leido');
}
