// NIP-96, kind 10096: HTTP file-storage server list.
//
// A kind 10096 event is the author's replaceable list of
// preferred file servers: one "server" tag per base http(s)
// URL, in order of preference. The relay only stores and
// broadcasts the list; it is not a file server itself. A
// client fetches /.well-known/nostr/nip96.json from a listed
// server to learn where to upload and download.
//
// This example signs a kind 10096 event, checks it with
// motivoArchivosHttpInvalido (the same validation ndart
// runs), and builds the discovery URL of the first server.
//
// Run it from the package root:
//
//   dart run example/nip96/kind10096.dart

import 'dart:convert';

import 'package:ndart/archivos_http.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/event.dart';

void main() {
  final claves = ClavesNostr.generar();

  final lista = Event.create(
    claves,
    kind: 10096,
    content: '',
    tags: [
      ['server', 'https://ejemplo.com/archivos'],
      ['server', 'https://respaldo.ejemplo.com'],
    ],
  );

  print('event valid: ${lista.validate() == null}');
  print('list valid: ${motivoArchivosHttpInvalido(lista) == null}');
  print('servers: ${servidoresArchivosHttp(lista)}');
  print('discovery: '
      '${urlWellKnownNip96(servidoresArchivosHttp(lista).first)}');
  print(const JsonEncoder.withIndent('  ').convert(lista.toJson()));
}
