// NIP-29, kind 9010: updating a group's pin list.
//
// Kind 9010 (`update-pin-list`) is a moderation event: only
// an admin may sign it, and it carries the complete new pin
// list, not a diff. Pins are `e` tags with the hex id of a
// pinned event and `a` tags with the coordinate of a pinned
// addressable event; an `e` pin that is not a 64-char hex id
// or an `a` pin that is not a coordinate is rejected. The
// relay stores it in the group's canonical moderation
// sequence and republishes the rebuilt pin list as kind
// 39005. Replaying the sequence (see reconstruccion_grupo)
// applies the latest 9010 and drops every earlier pin. Like
// every special group event (kinds 9000-9022) it must carry
// exactly one `h` tag naming the group, and it always gets
// an OK reply, accepted or rejected with the reason.
//
// Run it from the package root:
//
//   dart run example/nip29/kind9010.dart

import 'package:ndart/claves.dart';
import 'package:ndart/estado_grupo.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/moderacion_grupo.dart';

void main() {
  final admin = ClavesNostr.generar();
  final member = ClavesNostr.generar();

  // A message worth pinning in the group.
  final note = Evento.crear(
    member,
    kind: 9,
    content: 'hola',
    tags: const [
      ['h', 'club'],
    ],
  );

  final pins = Evento.crear(
    admin,
    kind: 9010,
    content: '',
    tags: [
      ['h', 'club'],
      ['e', note.id],
      ['a', '30023:${admin.publica}:reglas'],
    ],
  );
  print('update-pin-list kind: ${pins.kind}, '
      'special group event: ${esEventoGrupoEspecial(pins)}');

  // What the rebuilt group state keeps from that event: the
  // `e`/`a` tags, in order, as the current pin list.
  final estado = EstadoGrupo('club')
    ..pins.addAll([
      for (final t in pins.tags)
        if (t.length >= 2 && (t[0] == 'e' || t[0] == 'a')) [t[0], t[1]],
    ]);
  print('pins kept: ${estado.pins.length}, '
      'first pin is the note: ${estado.pins.first[1] == note.id}');
}
