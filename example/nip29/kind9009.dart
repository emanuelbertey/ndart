// NIP-29, kind 9009: create an invite code for a group.
//
// A group admin publishes kind 9009 (`group-create-invite`)
// with the `h` tag naming the group and a `code` tag holding
// the invite code. The relay does not store or broadcast this
// event: it keeps only a SHA-256 hash of the code, so reading
// the group never reveals a usable invite. Whoever joins with
// kind 9021 and the same `code` gets in once; the invite is
// then marked as used and cannot be replayed.
//
// Run it from the package root:
//
//   dart run example/nip29/kind9009.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/invitaciones_grupo.dart';

void main() {
  final admin = ClavesNostr.generar();

  // The admin creates an invite for group "club".
  final invitacion = Evento.crear(
    admin,
    kind: 9009,
    content: '',
    tags: [
      ['h', 'club'],
      ['code', 'secreto-123'],
    ],
  );
  print('create-invite kind: ${invitacion.kind}, '
      'valid: ${invitacion.validar() == null}');

  // What the relay stores is only the hash, never the code,
  // and the hash is bound to the group.
  final hash = hashInviteGrupo('club', 'secreto-123');
  print('stored hash: ${hash.substring(0, 16)}..., '
      'contains the code: ${hash.contains('secreto-123')}');
  print('same code, other group, same hash: '
      '${hashInviteGrupo('otro', 'secreto-123') == hash}');
}
