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

import 'package:ndart/keys.dart';
import 'package:ndart/event.dart';
import 'package:ndart/pow.dart';

void main() {
  final claves = NostrKeys.generate();

  // Mine a kind 1 note at difficulty 12: about 4096 hashes on
  // average. The nonce tag records the work and the commitment.
  final minado = minePow(
    claves,
    kind: 1,
    content: 'mined note',
    difficulty: 12,
  );
  print('mined id: ${minado.id}');
  print(
    'difficulty: ${idDifficulty(minado.id)}, '
    'committed: ${committedDifficulty(minado)}, '
    'valid: ${minado.validate() == null}',
  );

  // A relay requiring difficulty 12 accepts the mined note...
  print('meets minimum 12: ${powReason(minado, 12) == null}');

  // ...and rejects an ordinary unmined note with a pow: reason.
  final sinMinar = Event.create(claves, kind: 1, content: 'plain note');
  print(
    'unmined difficulty: ${idDifficulty(sinMinar.id)}, '
    'reason: ${powReason(sinMinar, 12)}',
  );
}
