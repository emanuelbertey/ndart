// NIP-13, kind 1: proof of work on a text note.
//
// An event's difficulty is the number of leading zero bits in
// its id. Mining varies the `nonce` tag until the id is hard
// enough; the tag's third value commits to the target
// difficulty, so a lucky cheap hash cannot pass as expensive
// work. A relay may require a minimum difficulty (advertised
// as `min_pow_difficulty` in its NIP-11 document) and reject
// events below it with a `pow:` reason.
//
// Run it from the package root:
//
//   dart run example/nip13/kind1.dart

import 'package:ndart/claves.dart';
import 'package:ndart/evento.dart';
import 'package:ndart/pow.dart';

void main() {
  final claves = ClavesNostr.generar();

  // Mine a kind 1 note at difficulty 12: about 4096 hashes on
  // average. The nonce tag records the work and the commitment.
  final minado = minarPow(
    claves,
    kind: 1,
    content: 'mined note',
    dificultad: 12,
  );
  print('mined id: ${minado.id}');
  print('difficulty: ${dificultadId(minado.id)}, '
      'committed: ${dificultadComprometida(minado)}, '
      'valid: ${minado.validar() == null}');

  // A relay requiring difficulty 12 accepts the mined note...
  print('meets minimum 12: ${motivoPow(minado, 12) == null}');

  // ...and rejects an ordinary unmined note with a pow: reason.
  final sinMinar = Evento.crear(claves, kind: 1, content: 'plain note');
  print('unmined difficulty: ${dificultadId(sinMinar.id)}, '
      'reason: ${motivoPow(sinMinar, 12)}');
}
