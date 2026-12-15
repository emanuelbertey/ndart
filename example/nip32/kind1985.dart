// NIP-32, kind 1985: labeling.
//
// A kind 1985 event attaches labels (`l`) from a namespace
// (`L`) to one or more targets: `e` event, `p` person, `a`
// addressable coordinate, `r` URL/relay or `t` topic. When
// `L` is declared, every `l` must carry as its third element
// a mark matching one of the declared namespaces; without
// `L`, a missing mark implies `ugc` and is accepted.
// `L`/`l` may also appear on other kinds as a self-report,
// where the label refers to the event itself. The relay
// only validates the shape and stores/broadcasts; readers
// decide whether a label is true.
//
// This example labels a note with a license, labels people
// under a topic without a namespace, self-reports a note,
// and shows a label whose mark was never declared.
//
// Run it from the package root:
//
//   dart run example/nip32/kind1985.dart

import 'package:ndart/claves.dart';
import 'package:ndart/etiqueta.dart';
import 'package:ndart/evento.dart';

void main() {
  final ana = ClavesNostr.generar();
  final beto = ClavesNostr.generar();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  final note =
      Evento.crear(ana, kind: 1, content: 'A note to label', createdAt: now);

  // A license label on the note, with its author as a
  // second target.
  final license = Evento.crear(beto,
      kind: 1985,
      content: 'MIT license',
      createdAt: now + 1,
      tags: [
        ['L', 'license'],
        ['l', 'MIT', 'license'],
        ['e', note.id],
        ['p', ana.publica],
      ]);
  print('license valid: ${motivoEtiquetaInvalida(license) == null}');

  // Without `L`, the mark is optional (`ugc` is implied):
  // here a topic label over two people.
  final topic =
      Evento.crear(beto, kind: 1985, content: '', createdAt: now + 2, tags: [
    ['l', 'permies'],
    ['p', ana.publica],
    ['p', beto.publica],
  ]);
  print('topic valid: ${motivoEtiquetaInvalida(topic) == null}');

  // Self-report: `L`/`l` on a kind 1 label the note itself.
  final selfReport = Evento.crear(ana,
      kind: 1,
      content: 'My own post, labeled by me',
      createdAt: now + 3,
      tags: [
        ['L', 'license'],
        ['l', 'MIT', 'license'],
      ]);
  print('self-report valid: '
      '${motivoEtiquetaInvalida(selfReport) == null}');

  // The mark must match a declared `L`, so the relay
  // rejects this label instead of storing it.
  final broken =
      Evento.crear(beto, kind: 1985, content: '', createdAt: now + 4, tags: [
    ['L', 'license'],
    ['l', 'MIT', 'other-namespace'],
    ['e', note.id],
  ]);
  print('undeclared mark: ${motivoEtiquetaInvalida(broken)}');
}
