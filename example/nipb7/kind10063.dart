// NIP-B7 (Blossom, BUD-03), kind 10063: the author's
// Blossom server list.
//
// Blossom stores blobs (images, videos, files) on plain
// HTTP servers, addressed by their sha256. An author
// publishes one replaceable kind 10063 event listing
// the servers they use, one "server" tag per base URL,
// in preference order: the first one is the most
// trusted. A client that finds a blob URL on a dead
// server takes the hash from that URL and retries it
// on the servers in this list.
//
// This example builds a kind 10063 list, validates it
// with motivoBlossomInvalido, reads the servers back
// with servidoresBlossom, and builds alternative URLs
// for a blob with urlsBlossomAlternativas. It also
// shows a malformed list (a repeated server) rejected.
//
// Run it from the package root:
//
//   dart run example/nipb7/kind10063.dart

import 'package:ndart/blossom.dart';
import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';

void main() {
  final author = ClavesNostr.generar();
  final list = Evento.crear(
    author,
    kind: 10063,
    content: '',
    tags: [
      ['server', 'https://blossom.example.com'],
      ['server', 'https://cdn.example.com'],
    ],
  );
  print('kind: ${list.kind}');
  print('rejection reason: ${motivoBlossomInvalido(list)}');
  print('servers: ${servidoresBlossom(list)}');

  // The same blob, retried on the author's servers: the
  // hash comes from the original URL and the ".png"
  // extension is kept.
  const hash =
      '5fe7df0e46ee6b14b5a8b8b92939e84e3ca5e3950eb630299742325d5ed9891b';
  final blobUrl = 'https://dead.example.com/$hash.png';
  print('hash: ${hashBlossomDeUrl(blobUrl)}');
  print('alternatives: '
      '${urlsBlossomAlternativas(blobUrl, servidoresBlossom(list))}');

  // A repeated server -- here disguised with a trailing
  // slash -- makes the list malformed.
  final broken = Evento.crear(
    author,
    kind: 10063,
    content: '',
    tags: [
      ['server', 'https://blossom.example.com'],
      ['server', 'https://blossom.example.com/'],
    ],
  );
  print('broken rejection reason: ${motivoBlossomInvalido(broken)}');
}
