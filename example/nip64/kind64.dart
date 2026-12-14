/// Minimal NIP-64 example: validate a kind 64 chess note.
/// English comments alongside code; compile with: dart run.
library;

import 'package:ndart/evento.dart';
import 'package:ndart/ajedrez.dart';

void main() {
  // Minimal valid Evento construction
  final e = Evento(
    id: '0' * 64,
    pubkey: '0' * 64,
    createdAt: 0,
    kind: 64,
    tags: const [],
    content: '1.e4 e5 1-0',
    sig: '0' * 128,
  );
  final err = motivoAjedrezInvalido(e);
  // err is null if PGN syntax is valid per NIP-64.
  print(err == null ? 'ok' : err);
}
