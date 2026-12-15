// NIP-CD, kind 31992: a slash-command definition.
//
// A service publishes an addressable kind 31992 event to
// define a command: `d` identifies the definition,
// `command` is the trigger without the leading `/`,
// `title` and `description` are shown to users, each
// ordered `arg` tag declares one typed argument, and
// each `s` tag scopes where the command applies. Users
// keep the commands they installed in a kind 10992 list,
// and an invocation is plain text at the start of any
// event's `content` (for example `/ban <pubkey> spam`):
// the relay only stores it, the service executes it.
//
// This example builds a `/ban` definition and an
// installed list pointing at it, checks both with the
// same shape validation the relay runs, then parses an
// invocation and its scope the way an executor would,
// plus a malformed definition it rejects.
//
// Run it from the package root:
//
//   dart run example/nipcd/kind31992.dart

import 'package:ndart/claves.dart';
import 'package:ndart/comando_slash.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/nip19.dart';

void main() {
  final service = ClavesNostr.generar();
  final user = ClavesNostr.generar();
  final target = ClavesNostr.generar();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // The definition: /ban takes a required pubkey and an
  // optional free-text reason, only in kind 9 chats.
  final definition =
      Evento.crear(service, kind: 31992, content: '', createdAt: now, tags: [
    ['d', 'ban1'],
    ['command', 'ban'],
    ['title', 'Ban a user'],
    ['description', 'Removes a user from the group.'],
    ['arg', 'target', 'pubkey', 'required', 'Who to ban'],
    ['arg', 'reason', 'text', 'optional', 'Why'],
    ['s', 'kind:9'],
  ]);
  print('definition kind ${definition.kind}: /ban');
  print('valid: ${motivoComandoSlashInvalido(definition) == null}');

  // The user installs it: kind 10992 with an `a` item
  // pointing at the 31992 coordinate.
  final installed =
      Evento.crear(user, kind: 10992, content: '', createdAt: now, tags: [
    ['a', '31992:${service.publica}:ban1'],
  ]);
  print('installed valid: '
      '${motivoComandoSlashInvalido(installed) == null}');

  // An invocation is plain text; the executor parses it
  // against the definition and checks the scope.
  final parsed = DefinicionSlash.desdeEvento(definition);
  final invocation = Evento.crear(user,
      kind: 9,
      content: '/ban@nostr:${codificarNpub(service.publica)} '
          '${target.publica} repeated spam',
      createdAt: now);
  print('in scope: ${alcanceSlashIncluye(parsed, invocation)}');
  print('arguments: ${invocacionSlash(parsed, invocation)}');

  // The trigger goes without the leading `/`.
  final badTrigger =
      Evento.crear(service, kind: 31992, content: '', createdAt: now, tags: [
    ['d', 'ban2'],
    ['command', '/ban'],
    ['title', 'Ban a user'],
    ['description', 'Removes a user from the group.'],
  ]);
  print('trigger with slash rejected: '
      '${motivoComandoSlashInvalido(badTrigger)}');
}
