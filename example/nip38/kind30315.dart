// NIP-38, kind 30315: a user status.
//
// Kind 30315 is addressable: the `d` tag is the status
// type (`general` and `music` are defined by the spec,
// other types are accepted), `content` is the status text
// (empty clears the status), and it may carry at most one
// link: `r` URL/URI, `p` profile, `e` note or `a`
// addressable coordinate. An optional NIP-40 `expiration`
// tag says when the status stops applying. A new status
// of the same type replaces the previous one, while
// `general` and `music` coexist. The relay only validates
// the shape and stores/broadcasts.
//
// This example builds a general status and a music status,
// checks them with the same validation the relay runs, and
// shows a broken status with two links.
//
// Run it from the package root:
//
//   dart run example/nip38/kind30315.dart

import 'package:ndart/claves.dart';
import 'package:ndart/estado.dart';
import 'package:ndart/evento.dart';

void main() {
  final ana = ClavesNostr.generar();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // A general status that expires in one hour.
  final general = Evento.crear(ana,
      kind: 30315,
      content: 'Working on ndart',
      createdAt: now,
      tags: [
        ['d', 'general'],
        ['expiration', '${now + 3600}'],
      ]);
  print('general valid: ${motivoEstadoInvalido(general) == null}');

  // A music status with its single `r` link.
  final music = Evento.crear(ana,
      kind: 30315,
      content: 'Listening to something',
      createdAt: now + 10,
      tags: [
        ['d', 'music'],
        ['r', 'spotify:search:something'],
      ]);
  print('music valid: ${motivoEstadoInvalido(music) == null}');

  // Only one link is allowed, so the relay rejects this
  // status instead of storing it.
  final broken = Evento.crear(ana,
      kind: 30315,
      content: 'Two links',
      createdAt: now + 20,
      tags: [
        ['d', 'general'],
        ['r', 'https://example.com'],
        ['p', ana.publica],
      ]);
  print('two links: ${motivoEstadoInvalido(broken)}');
}
