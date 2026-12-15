// NIP-94, kind 1063: file metadata.
//
// A kind 1063 event describes a file hosted somewhere else:
// the content is a human-readable description and the tags
// carry the download "url", the lowercase MIME type "m", the
// SHA-256 of the file "x" and of the original "ox" (all four
// required), plus optional tags such as "size", "dim" and
// "alt". The relay validates the shape but never downloads
// the file; clients check the hash after downloading.
//
// This example signs a kind 1063 event and checks it with
// motivoArchivoInvalido, the same validation ndart runs.
//
// Run it from the package root:
//
//   dart run example/nip94/kind1063.dart

import 'dart:convert';

import 'package:ndart/archivo.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';

void main() {
  final claves = ClavesNostr.generar();

  // Placeholder hashes: a real event carries the actual
  // SHA-256 of the file (and of the original, if transformed).
  final hash = 'a' * 64;

  final archivo = Evento.crear(
    claves,
    kind: 1063,
    content: 'A photo of the harbour at dawn.',
    tags: [
      ['url', 'https://ejemplo.com/fotos/puerto.jpg'],
      ['m', 'image/jpeg'],
      ['x', hash],
      ['ox', hash],
      ['size', '245760'],
      ['dim', '1920x1080'],
      ['alt', 'Boats in a harbour at dawn'],
    ],
  );

  print('event valid: ${archivo.validar() == null}');
  print('metadata valid: ${motivoArchivoInvalido(archivo) == null}');
  print(const JsonEncoder.withIndent('  ').convert(archivo.aJson()));
}
