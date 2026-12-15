// NIP-C0, kind 1337: a code snippet.
//
// A kind 1337 event shares a piece of code: the code
// itself goes in `content`, and optional tags describe
// it. Here `l` is the lowercase language (not a NIP-32
// label), `name` is the file name, `extension` has no
// dot, `license` is a repeatable SPDX identifier for
// multi-licensing, `dep` repeats once per dependency,
// and `repo` is a standard URL or a NIP-34 repository
// coordinate with an optional relay hint.
//
// This example builds a complete snippet and a minimal
// one with no tags, then checks both with the same shape
// validation the relay runs, plus a malformed snippet
// it rejects.
//
// Run it from the package root:
//
//   dart run example/nipc0/kind1337.dart

import 'package:ndart/claves.dart';
import 'package:ndart/codigo.dart';
import 'package:ndart/evento.dart';

void main() {
  final dev = ClavesNostr.generar();
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // A complete snippet, described by its tags.
  final snippet = Evento.crear(dev,
      kind: 1337,
      content: "void main() {\n  print('Hello, Nostr!');\n}",
      createdAt: now,
      tags: [
        ['l', 'dart'],
        ['name', 'hello.dart'],
        ['extension', 'dart'],
        ['description', 'A tiny Dart greeting'],
        ['runtime', 'dart 3'],
        ['license', 'MIT'],
        ['license', 'Apache-2.0'],
        ['dep', 'ndart'],
        ['repo', 'https://example.com/hello'],
      ]);
  print('snippet kind ${snippet.kind}: ${snippet.content}');
  print('valid: ${motivoCodigoInvalido(snippet) == null}');

  // The minimum: just code, no optional tags.
  final minimal =
      Evento.crear(dev, kind: 1337, content: 'print("hi")', createdAt: now);
  print('minimal valid: ${motivoCodigoInvalido(minimal) == null}');

  // The language must be lowercase, without spaces.
  final badLanguage = Evento.crear(dev,
      kind: 1337,
      content: 'print("hi")',
      createdAt: now,
      tags: [
        ['l', 'Dart'],
      ]);
  print('uppercase language rejected: '
      '${motivoCodigoInvalido(badLanguage)}');
}
