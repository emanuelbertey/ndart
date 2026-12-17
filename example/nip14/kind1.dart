// NIP-14, kind 1: text note with a subject.
//
// A kind 1 note may carry one ["subject", <string>] tag so
// clients can list threads like an email inbox and copy the
// subject (often prefixed with "Re:") into replies. The
// subject is a single non-empty line; keeping it under 80
// characters is recommended, not required.
//
// This example signs a kind 1 note with a subject, checks it
// with invalidSubjectReason (the same validation ndart runs),
// and shows a duplicated subject tag being rejected.
//
// Run it from the package root:
//
//   dart run example/nip14/kind1.dart

import 'dart:convert';

import 'package:ndart/subject.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/event.dart';

void main() {
  final autora = ClavesNostr.generar();

  final nota = Event.create(
    autora,
    kind: 1,
    content: 'The relay now keeps subjects on notes.',
    tags: [
      ['subject', 'Release notes'],
    ],
  );

  print('event valid: ${nota.validate() == null}');
  print('subject valid: ${invalidSubjectReason(nota) == null}');

  final duplicado = Event.create(
    autora,
    kind: 1,
    content: 'Two subjects would confuse the thread list.',
    tags: [
      ['subject', 'One'],
      ['subject', 'Two'],
    ],
  );
  print('duplicate subject rejected: ${invalidSubjectReason(duplicado)}');

  print(const JsonEncoder.withIndent('  ').convert(nota.toJson()));
}
